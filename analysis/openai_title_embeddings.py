"""Cache full-length OpenAI title vectors. The API receives title strings only."""

import base64
import hashlib
import sqlite3

import numpy as np
import pandas as pd

MODEL = "text-embedding-3-large"
DIMENSIONS = 3072


def title_vectors(titles, cache_path):
    unique = list(titles.unique())
    hashes = {
        title: hashlib.sha256(title.encode("utf-8")).hexdigest() for title in unique
    }
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(cache_path)
    try:
        db.execute(
            "CREATE TABLE IF NOT EXISTS vectors (model TEXT, hash TEXT, vector BLOB, PRIMARY KEY(model, hash))"
        )
        vectors = {
            key: np.frombuffer(vector, dtype="<f4")
            for key, vector in db.execute(
                "SELECT hash, vector FROM vectors WHERE model = ?", (MODEL,)
            )
        }
        missing = [
            title for title in unique if title.strip() and hashes[title] not in vectors
        ]
        if missing:
            from openai import OpenAI

            client = OpenAI(base_url="https://api.openai.com/v1", timeout=90)
            for start in range(0, len(missing), 128):
                batch = missing[start : start + 128]
                response = client.embeddings.create(
                    model=MODEL,
                    input=batch,
                    dimensions=DIMENSIONS,
                    encoding_format="base64",
                )
                entries = sorted(response.data, key=lambda entry: entry.index)
                if [entry.index for entry in entries] != list(range(len(batch))):
                    raise ValueError("Embedding response is missing a title index")
                with db:
                    for title, entry in zip(batch, entries):
                        raw = base64.b64decode(entry.embedding, validate=True)
                        v = np.frombuffer(raw, dtype="<f4")
                        if v.size != DIMENSIONS or not np.isfinite(v).all():
                            raise ValueError(
                                "Invalid title vector returned by the embeddings service"
                            )
                        key = hashes[title]
                        db.execute(
                            "INSERT OR REPLACE INTO vectors VALUES (?, ?, ?)",
                            (MODEL, key, raw),
                        )
                        vectors[key] = v
                print(
                    f"{min(start + len(batch), len(missing))}/{len(missing)} new title vectors cached",
                    flush=True,
                )
    finally:
        db.close()
    empty = np.zeros(DIMENSIONS, dtype=np.float32)
    values = np.stack(
        [vectors[hashes[title]] if title.strip() else empty for title in titles]
    )
    norms = np.linalg.norm(values, axis=1, keepdims=True)
    np.divide(values, norms, out=values, where=norms > 0)
    return pd.DataFrame(values, index=titles.index).add_prefix("openai_")
