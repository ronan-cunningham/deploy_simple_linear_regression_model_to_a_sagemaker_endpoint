# SageMaker Endpoint Project

This project shows how to package, test, and deploy a simple scikit-learn model to AWS SageMaker using Docker, S3, and CloudFormation.
The workflow is managed with a `Makefile` to keep steps repeatable.

---


## Quick Start

1. **Train & Package locally**
   ```
   make train
   make package
   ```

2. **Bootstrap S3 bucket**

   ```
	make create_bucket
   ```

3. **Upload model**
   ```
   make upload
   ```

4. **Deploy endpoint**

   ```
   make deploy_full
   ```

5. **Test Endpoint**

   ```
   make invoke
   ```

# How It Works

The project builds, packages, and deploys a simple scikit-learn linear regression model to SageMaker.

train.py fits the model and saves it as model.joblib.

The model and inference script (code/app.py) are packaged into a .tar.gz.

CloudFormation provisions the S3 bucket, IAM roles, and SageMaker endpoint.

The endpoint exposes /ping for health checks and /invocations for predictions.

Logs flow to CloudWatch for observability.

```
                 +------------------+
                 |   train.py       |
                 |  (scikit-learn)  |
                 +--------+---------+
                          |
                          v
                 +------------------+
                 |  model.joblib    |
                 |  + code/app.py   |
                 +--------+---------+
                          |
                  package & tar.gz
                          |
                          v
                 +------------------+
                 |   S3 Bucket      |
                 | (model.tar.gz)   |
                 +--------+---------+
                          |
                  CloudFormation deploy
                          |
                          v
        +-----------------+-----------------+
        |  SageMaker Model / Endpoint       |
        |  (scikit-learn 1.2 container)     |
        +-----------------+-----------------+
                          |
         +----------------+-----------------+
         |                                |
   +-----v-----+                   +------v------+
   |  /ping    |                   | /invocations|
   | Health    |                   | Predictions |
   +-----------+                   +-------------+
                          |
                          v
                 +------------------+
                 | CloudWatch Logs  |
                 +------------------+


```


#    Makefile Targets

| Target              | Description                                                                |
| ------------------- | -------------------------------------------------------------------------- |
| `help`            | Show available make targets                                                |
| `train`           | Run training inside SageMaker image, output `model.joblib`               |
| `package`         | Create model tarball (`model-<timestamp>.tar.gz`) with code + artifacts  |
| `serve`           | Serve model locally via Docker on `http://localhost:8080`                |
| `stop`            | Stop the local Docker container                                            |
| `test-local`      | Test `/ping`and `/invocations`on the local container                   |
| `create_bucket`   | Deploy CloudFormation in*buckets-only*mode and write bucket name to file |
| `print_bucket`    | Print the discovered SageMaker S3 bucket                                   |
| `upload`          | Upload packaged model tarball to S3 bucket                                 |
| `deploy_full`     | Deploy full CloudFormation stack (Model + Endpoint) and wait until ready   |
| `print_endpoint`  | Print cached endpoint name and URL                                         |
| `wait`            | Wait until the SageMaker endpoint status is `InService`                  |
| `invoke`          | Invoke live endpoint with a sample JSON payload                            |
| `describe`        | Show endpoint and config details                                           |
| `logs`            | Tail CloudWatch logs for the deployed endpoint                             |
| `cleanup`         | Delete the CloudFormation stack (removes endpoint, model, config, bucket)  |
| `nuke_bucket`     | Force-empty the SageMaker bucket (all versions) before cleanup (dangerous) |
| `print_timestamp` | Show current stable release timestamp                                      |
| `new_timestamp`   | Reset timestamp and save it to `.orig_timestamp`                         |
| `clean`           | Remove local build artifacts and stop local container                      |
