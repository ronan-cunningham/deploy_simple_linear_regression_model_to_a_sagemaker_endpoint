import os, json, joblib, numpy as np
def model_fn(model_dir):
    return joblib.load(os.path.join(model_dir, "model.joblib"))
def input_fn(body, content_type):
    if content_type == "application/json":
        return np.array(json.loads(body))
    raise ValueError("Unsupported content type")
def predict_fn(x, model):
    return model.predict(x)
def output_fn(pred, accept):
    return json.dumps(np.asarray(pred).tolist())
