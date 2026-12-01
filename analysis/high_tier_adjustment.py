"""Regenerate the applicant-sorting robustness table with make -C writeup high-tier-adjustment.

Uses R/data.table, numpy, pandas, scipy, scikit-learn, torch and sentence-transformers.
Title vectors are computed locally with the pinned all-MiniLM-L6-v2 revision below.
"""

from pathlib import Path
import subprocess
import argparse
import tempfile

import numpy as np
import pandas as pd
from scipy.stats import t
from sklearn.compose import ColumnTransformer
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.impute import SimpleImputer
from sklearn.linear_model import Ridge
from sklearn.metrics import r2_score
from sklearn.model_selection import GridSearchCV, KFold, StratifiedKFold
from sklearn.pipeline import Pipeline, make_pipeline
from sklearn.preprocessing import OneHotEncoder, StandardScaler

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


def model(use_title, embedding_cols):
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
    if embedding_cols:
        features.append(("embedding", "passthrough", embedding_cols))
    return Pipeline(
        [
            ("features", ColumnTransformer(features)),
            ("ridge", Ridge(solver="lsqr", tol=1e-7)),
        ]
    )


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


def fit_scores(data, target, seed, use_title, embedding_cols):
    z = data.shown.to_numpy()
    y = data[target].to_numpy()
    pred = np.empty(len(data))
    for train, test in StratifiedKFold(5, shuffle=True, random_state=seed).split(
        data, z
    ):
        control = train[z[train] == 0]
        inner = KFold(4, shuffle=True, random_state=seed)
        fit = GridSearchCV(
            model(use_title, embedding_cols),
            {"ridge__alpha": [1, 5, 20, 80, 320]},
            cv=inner,
            scoring="neg_mean_squared_error",
        )
        fit.fit(data.iloc[control], y[control])
        pred[test] = fit.predict(data.iloc[test])
    return pred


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


def table_rows(data):
    embeddings = title_embeddings(data["opening_title"])
    data = pd.concat([data, embeddings], axis=1)
    specifications = [
        ("Opening characteristics", False, []),
        ("Plus title words", True, []),
        ("Plus title words and embeddings", True, list(embeddings.columns)),
    ]
    rows = [
        r"\begin{tabular}{lrrcr}",
        r"\toprule",
        r"Predictors & Estimate & SE & 95\% CI & Hidden $R^2$ (\%) \\",
        r"\midrule",
    ]
    shown = data["shown"].to_numpy()
    for outcome, label in [("earnings", "Prior earnings"), ("hours", "Prior hours")]:
        y = data[outcome].to_numpy()
        rows.append(r"\multicolumn{5}{l}{\textit{" + label + r"}} \\")
        comparisons = [("Unadjusted", difference_in_means(y, shown), "--")]
        for name, use_title, embedding_cols in specifications:
            # Each opening gets three predictions; none uses its own outcome.
            predictions = [
                fit_scores(data, outcome, seed, use_title, embedding_cols)
                for seed in (2026, 37, 811)
            ]
            score = np.mean(predictions, axis=0)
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
    args = parser.parse_args()
    rows = table_rows(opening_data(args.applications))
    args.output.write_text(rows, encoding="utf-8")


if __name__ == "__main__":
    main()
