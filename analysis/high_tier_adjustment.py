"""Regenerate the applicant-sorting robustness table with make -C writeup high-tier-adjustment.

Uses R/data.table, numpy, pandas, scipy, scikit-learn, torch and sentence-transformers.
MiniLM runs locally. For the OpenAI comparison, install openai and set OPENAI_API_KEY
on first run; only distinct title strings are sent. Subsequent runs reuse the local cache.
"""

from pathlib import Path
import subprocess
import argparse
import tempfile

import numpy as np
import pandas as pd
from scipy.linalg import eigh
from scipy.stats import t
from sklearn.compose import ColumnTransformer
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.impute import SimpleImputer
from sklearn.metrics import r2_score
from sklearn.model_selection import KFold, StratifiedKFold
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import KernelCenterer, OneHotEncoder, StandardScaler
from sklearn.metrics.pairwise import linear_kernel

from openai_title_embeddings import title_vectors

CATEGORICAL = [
    "level1",
    "level2",
    "first_skill",
    "second_skill",
    "duration_weeks",
    "odesk_hours_pref",
    "has_attachment",
    "employer_country",
    "month",
]
NUMERIC = [
    "job_desc_length",
    "prior_spend",
    "prior_economic_openings",
    "prior_contractors",
    "tenure_days",
]


def listing_features(use_title):
    features = [
        ("metadata", OneHotEncoder(handle_unknown="ignore"), CATEGORICAL),
        (
            "history",
            make_pipeline(
                SimpleImputer(strategy="median", add_indicator=True), StandardScaler()
            ),
            NUMERIC,
        ),
    ]
    if use_title:
        features.append(
            (
                "title",
                TfidfVectorizer(ngram_range=(1, 2), min_df=3, sublinear_tf=True),
                "opening_title",
            )
        )
    return ColumnTransformer(features)


def difference_in_means(outcome, shown):
    treated = outcome[shown == 1]
    hidden = outcome[shown == 0]
    var_t = treated.var(ddof=1) / len(treated)
    var_h = hidden.var(ddof=1) / len(hidden)
    effect = treated.mean() - hidden.mean()
    se = np.sqrt(var_t + var_h)
    df = (var_t + var_h) ** 2 / (
        var_t**2 / (len(treated) - 1) + var_h**2 / (len(hidden) - 1)
    )
    margin = t.ppf(0.975, df) * se
    return 100 * np.array([effect, se, effect - margin, effect + margin])


PENALTIES = np.array([1, 5, 20, 80, 320])


def ridge_predictions(data, outcomes, train, test, use_title, title_kernel):
    """Predict both outcomes at every penalty, with a free intercept.

    The linear kernel of concatenated features is the sum of their linear kernels.
    Working in opening space avoids repeatedly fitting thousands of title columns.
    """
    features = listing_features(use_title)
    x = features.fit_transform(data.iloc[train])
    k_train = linear_kernel(x)
    k_test = linear_kernel(features.transform(data.iloc[test]), x)
    if title_kernel is not None:
        k_train += title_kernel[np.ix_(train, train)]
        k_test += title_kernel[np.ix_(test, train)]
    center = KernelCenterer()
    eigenvalues, basis = eigh(center.fit_transform(k_train))
    y = outcomes[train]
    projections = basis.T @ (y - y.mean(axis=0))
    weights = projections[:, None, :] / (
        eigenvalues[:, None, None] + PENALTIES[None, :, None]
    )
    return np.einsum("ij,jpo->ipo", center.transform(k_test) @ basis, weights) + y.mean(
        axis=0
    )


def fit_scores(data, outcomes, seed, use_title, title_kernel):
    shown = data.shown.to_numpy()
    predictions = np.empty_like(outcomes)
    folds = StratifiedKFold(5, shuffle=True, random_state=seed)
    for train, test in folds.split(data, shown):
        control = train[shown[train] == 0]
        errors = []
        for inner_train, inner_test in KFold(4, shuffle=True, random_state=seed).split(
            control
        ):
            validation = control[inner_test]
            candidates = ridge_predictions(
                data,
                outcomes,
                control[inner_train],
                validation,
                use_title,
                title_kernel,
            )
            errors.append(
                np.mean((outcomes[validation, None, :] - candidates) ** 2, axis=0)
            )
        best = np.mean(errors, axis=0).argmin(axis=0)
        candidates = ridge_predictions(
            data, outcomes, control, test, use_title, title_kernel
        )
        predictions[test] = candidates[:, best, np.arange(outcomes.shape[1])]
    return predictions


MODEL_ID = "sentence-transformers/all-MiniLM-L6-v2"
MODEL_REVISION = "1110a243fdf4706b3f48f1d95db1a4f5529b4d41"
ROOT = Path(__file__).resolve().parents[1]


def opening_data(input_file):
    with tempfile.TemporaryDirectory() as tmp:
        csv = Path(tmp) / "openings.csv"
        subprocess.run(
            [
                "Rscript",
                "--vanilla",
                str(Path(__file__).with_name("high_tier_openings.R")),
                str(input_file),
                str(csv),
            ],
            check=True,
        )
        data = pd.read_csv(csv)
    for name in CATEGORICAL:
        data[name] = data[name].fillna("(missing)").astype(str)
    for name in NUMERIC:
        data[name] = np.log1p(data[name].clip(lower=0))
    data["opening_title"] = data["opening_title"].fillna("")
    return data


def title_embeddings(titles):
    import torch
    from sentence_transformers import SentenceTransformer

    torch.set_num_threads(3)
    encoder = SentenceTransformer(MODEL_ID, revision=MODEL_REVISION, device="cpu")
    unique = titles.unique()
    vectors = encoder.encode(
        unique.tolist(),
        batch_size=64,
        normalize_embeddings=True,
        show_progress_bar=False,
    )
    return (
        pd.DataFrame(vectors, index=unique)
        .loc[titles]
        .reset_index(drop=True)
        .add_prefix("embedding_")
    )


def table_rows(data, cache_path):
    outcomes = data[["earnings", "hours"]].to_numpy()
    mini = title_embeddings(data["opening_title"]).to_numpy()
    openai = title_vectors(data["opening_title"], cache_path).to_numpy()
    specifications = [
        ("Opening characteristics", False, None),
        ("Plus title words", True, None),
        ("Plus title words and MiniLM", True, mini),
        ("Plus title words and OpenAI", True, openai),
    ]
    scores = {}
    for label, use_title, vectors in specifications:
        # These pretrained vectors depend only on the title, not on the assignment or outcome.
        kernel = (
            linear_kernel(vectors.astype(np.float64)) if vectors is not None else None
        )
        scores[label] = np.mean(
            [
                fit_scores(data, outcomes, seed, use_title, kernel)
                for seed in (2026, 37, 811)
            ],
            axis=0,
        )
        print("Completed", label, flush=True)
    rows = [
        r"\begin{tabular}{lrrcr}",
        r"\toprule",
        r"Predictors & Estimate & SE & 95\% CI & Hidden $R^2$ (\%) \\",
        r"\midrule",
    ]
    shown = data["shown"].to_numpy()
    for column, label in enumerate(["Prior earnings", "Prior hours"]):
        y = outcomes[:, column]
        rows.append(r"\multicolumn{5}{l}{\textit{" + label + r"}} \\")
        comparisons = [("Unadjusted", difference_in_means(y, shown), "--")]
        for name, predicted in scores.items():
            score = predicted[:, column]
            hidden = shown == 0
            r2 = r2_score(y[hidden], score[hidden])
            comparisons.append(
                (name, difference_in_means(y - score, shown), f"{100 * r2:.1f}")
            )
        for name, (effect, se, lower, upper), r2 in comparisons:
            rows.append(
                f"{name} & {effect:.2f} & {se:.2f} & $[{lower:.2f}, {upper:.2f}]$ & {r2} "
                + r"\\"
            )
        rows.append(r"\addlinespace")
    return "\n".join(rows[:-1] + [r"\bottomrule", r"\end{tabular}"]) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--applications",
        type=Path,
        default=ROOT / "etl/transformed/small_applications.rds",
    )
    parser.add_argument(
        "--output", type=Path, default=ROOT / "writeup/tables/high_tier_adjustment.tex"
    )
    parser.add_argument(
        "--embedding-cache",
        type=Path,
        default=ROOT / ".gitignored/openai-title-embeddings.sqlite",
    )
    args = parser.parse_args()
    rows = table_rows(opening_data(args.applications), args.embedding_cache)
    args.output.write_text(rows, encoding="utf-8")


if __name__ == "__main__":
    main()
