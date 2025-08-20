# =================== CONFIG ===================
USER_ENV        ?= ronan
REGION          ?= eu-west-1
AWS_PROFILE     ?=
CLI_PROFILE     := $(if $(AWS_PROFILE),--profile $(AWS_PROFILE),)

ENVIRONMENT     ?= $(USER_ENV)

# Names
STACK_NAME      ?= sagemaker-endpoint3-$(USER_ENV)
ENDPOINT_NAME   ?= sm-min-endpoint

# ---- Stable release timestamp (persisted) ----
TIMESTAMP_FILE  := .orig_timestamp
ORIG_TIMESTAMP  := $(shell if [ -f $(TIMESTAMP_FILE) ]; then cat $(TIMESTAMP_FILE); else date +%Y%m%d%H%M%S | tee $(TIMESTAMP_FILE); fi)

# ---- S3 bucket discovery (written by create_bucket) ----
BUCKET_FILE     := .sagemaker_bucket
S3_BUCKET       ?= $(shell test -f $(BUCKET_FILE) && cat $(BUCKET_FILE))

# Artifact naming (local + S3)
ART_DIR         := sagemaker-min
MODEL_BASENAME  ?= model-$(ORIG_TIMESTAMP).tar.gz
MODEL_TAR       := $(ART_DIR)/$(MODEL_BASENAME)
MODEL_KEY       ?= models/$(MODEL_BASENAME)
MODEL_S3_URI    := s3://$(S3_BUCKET)/$(MODEL_KEY)

# SageMaker names (derived)
MODEL_NAME      := $(ENDPOINT_NAME)-model
CFG_NAME        := $(ENDPOINT_NAME)-config

# Docker / framework image
DOCKER_PLATFORM ?= --platform linux/amd64
IMAGE           ?= 141502667606.dkr.ecr.$(REGION).amazonaws.com/sagemaker-scikit-learn:1.2-1-cpu-py3

# Cached outputs
ENDPOINT_NAME_FILE := .endpoint_name
ENDPOINT_URL_FILE  := .endpoint_url
LOG_GROUP_FILE     := .log_group

# =================== PHONY ===================
.PHONY: help print_timestamp new_timestamp login pull train package serve stop test-local create_bucket print_bucket upload deploy_full print_endpoint print_logs wait invoke describe logs cleanup clean

# =================== HELPERS ===================
help:
	@echo "Targets:"
	@echo "  create_bucket  - Deploy CFN in buckets-only mode; caches $(BUCKET_FILE)"
	@echo "  train          - Train in container (writes $(ART_DIR)/model.joblib)"
	@echo "  package        - Tar model + code into $(MODEL_TAR)"
	@echo "  serve          - Run container locally on :8080"
	@echo "  test-local     - /ping and /invocations locally"
	@echo "  upload         - Upload $(MODEL_TAR) to $(MODEL_S3_URI)"
	@echo "  deploy_full    - Deploy full CFN, wait, cache endpoint + log group"
	@echo "  print_endpoint - Print cached endpoint name/url"
	@echo "  print_logs     - Print cached log group name"
	@echo "  wait           - Wait for endpoint InService"
	@echo "  invoke         - Call endpoint via AWS CLI"
	@echo "  logs           - Tail CloudWatch logs"
	@echo "  cleanup        - Delete endpoint/config/model"
	@echo "  print_timestamp / new_timestamp - Show/reset stable release timestamp"

print_timestamp:
	@echo "ORIG_TIMESTAMP=$(ORIG_TIMESTAMP) (from $(TIMESTAMP_FILE))"

new_timestamp:
	@date +%Y%m%d%H%M%S | tee $(TIMESTAMP_FILE) >/dev/null
	@echo "Reset ORIG_TIMESTAMP to $$(cat $(TIMESTAMP_FILE))"

# =================== DOCKER / IMAGE ===================
login:
	aws ecr get-login-password --region $(REGION) \
	| docker login --username AWS --password-stdin $$(echo $(IMAGE) | cut -d/ -f1)

pull: login
	docker pull $(DOCKER_PLATFORM) $(IMAGE)

# =================== LOCAL TRAIN / PACKAGE ===================
train: pull
	@mkdir -p $(ART_DIR)
	docker run --rm $(DOCKER_PLATFORM) \
	  -v "$$(pwd)/$(ART_DIR):/work" \
	  $(IMAGE) bash -lc "python /work/train.py && ls -l /work"

package:
	@test -f "$(ART_DIR)/model.joblib" || (echo "Missing $(ART_DIR)/model.joblib. Run 'make train' first." && exit 1)
	@test -f "$(ART_DIR)/code/app.py" || (echo "Missing $(ART_DIR)/code/app.py" && exit 1)
	tar -czf "$(MODEL_TAR)" -C "$(ART_DIR)" model.joblib code/
	@echo "Created: $(MODEL_TAR)"

serve: pull
	docker run -d --rm --name sm-local $(DOCKER_PLATFORM) -p 8080:8080 \
	  -v "$$(pwd)/$(ART_DIR):/opt/ml/model" \
	  -e SAGEMAKER_PROGRAM=app.py \
	  -e SAGEMAKER_SUBMIT_DIRECTORY=/opt/ml/model/code \
	  $(IMAGE) serve
	@echo "Local server on http://localhost:8080 (use 'make test-local')"

stop:
	- docker stop sm-local >/dev/null 2>&1 || true

test-local:
	@echo "==> /ping"
	@curl -s -S -i http://localhost:8080/ping | sed -n '1,3p' || true
	@echo
	@echo "==> /invocations"
	@curl -s -S -X POST http://localhost:8080/invocations \
	  -H "Content-Type: application/json" \
	  -d '[[1,1],[2,1],[5,3]]' && echo

# =================== BUCKET BOOTSTRAP ===================
create_bucket:
	@echo "Deploying S3 buckets via CloudFormation..."
	aws cloudformation deploy \
	  --template-file cloudformation/sagemaker_endpoint.yml \
	  --stack-name "$(STACK_NAME)" \
	  --parameter-overrides Environment="$(ENVIRONMENT)" DeploymentMode=buckets-only \
	  --capabilities CAPABILITY_NAMED_IAM \
	  --region "$(REGION)" \
	  --no-cli-pager \
	  $(CLI_PROFILE) >/dev/null
	@echo "Waiting for stack completion..."
	aws cloudformation wait stack-create-complete \
	  --stack-name "$(STACK_NAME)" \
	  --region "$(REGION)" \
	  $(CLI_PROFILE)
	@echo "Fetching SageMaker bucket name from stack outputs..."
	@SAGEMAKER_BUCKET=$$(aws cloudformation describe-stacks \
	  --stack-name "$(STACK_NAME)" \
	  --query 'Stacks[0].Outputs[?OutputKey==`SageMakerBucketName`].OutputValue' \
	  --output text \
	  --region "$(REGION)" \
	  $(CLI_PROFILE)); \
	if [ -z "$$SAGEMAKER_BUCKET" ] || [ "$$SAGEMAKER_BUCKET" = "None" ]; then \
	  echo "Could not find Output 'SageMakerBucketName' on stack $(STACK_NAME)" >&2; exit 3; \
	fi; \
	echo "$$SAGEMAKER_BUCKET" > "$(BUCKET_FILE)"; \
	echo "SageMaker bucket: $$SAGEMAKER_BUCKET"; \
	echo "Saved to $(BUCKET_FILE)"; \
	echo "Export for your shell:  export S3_BUCKET=$$SAGEMAKER_BUCKET"

print_bucket:
	@test -f "$(BUCKET_FILE)" || (echo "No $(BUCKET_FILE) yet. Run 'make create_bucket' first." && exit 1)
	@echo -n "SageMaker bucket: "; cat "$(BUCKET_FILE)"

# =================== S3 UPLOAD ===================
upload: package create_bucket
	@test -n "$(S3_BUCKET)" || (echo "S3_BUCKET not set and $(BUCKET_FILE) missing."; exit 1)
	aws s3 cp "$(MODEL_TAR)" "$(MODEL_S3_URI)" --region "$(REGION)" $(CLI_PROFILE)
	@echo "Uploaded: $(MODEL_S3_URI)"

# =================== CFN DEPLOY (FULL) ===================
deploy_full:
	@set -e; \
	echo "Checking if stack exists..."; \
	if aws cloudformation describe-stacks --stack-name "$(STACK_NAME)" --region "$(REGION)" $(CLI_PROFILE) >/dev/null 2>&1; then \
	  WAITER=stack-update-complete; echo "Using $$WAITER"; \
	else \
	  WAITER=stack-create-complete; echo "Using $$WAITER"; \
	fi; \
	echo "Deploying SageMaker endpoint..."; \
	aws cloudformation deploy \
	  --template-file cloudformation/sagemaker_endpoint.yml \
	  --stack-name "$(STACK_NAME)" \
	  --parameter-overrides Environment="$(ENVIRONMENT)" DeploymentMode=full ModelDataUrl=$(MODEL_S3_URI) ModelVersion=$(ORIG_TIMESTAMP) \
	  --capabilities CAPABILITY_NAMED_IAM \
	  --region "$(REGION)" \
	  --no-cli-pager \
	  $(CLI_PROFILE); \
	echo "Waiting for deployment to complete..."; \
	aws cloudformation wait $$WAITER --stack-name "$(STACK_NAME)" --region "$(REGION)" $(CLI_PROFILE); \
	echo "Fetching endpoint + log group outputs..."; \
	NAME=$$(aws cloudformation describe-stacks --stack-name "$(STACK_NAME)" --query 'Stacks[0].Outputs[?OutputKey==`SageMakerEndpointName`].OutputValue' --output text --region "$(REGION)" $(CLI_PROFILE)); \
	URL=$$(aws cloudformation describe-stacks --stack-name "$(STACK_NAME)" --query 'Stacks[0].Outputs[?OutputKey==`SageMakerEndpointUrl`].OutputValue'  --output text --region "$(REGION)" $(CLI_PROFILE)); \
	LG=$$(aws cloudformation describe-stacks   --stack-name "$(STACK_NAME)" --query 'Stacks[0].Outputs[?OutputKey==`SageMakerLogGroupName`].OutputValue'   --output text --region "$(REGION)" $(CLI_PROFILE)); \
	if [ -z "$$NAME" ] || [ "$$NAME" = "None" ]; then echo "ERROR: Output SageMakerEndpointName not found"; exit 2; fi; \
	echo "$$NAME" > "$(ENDPOINT_NAME_FILE)"; echo "$$URL" > "$(ENDPOINT_URL_FILE)"; echo "$$LG" > "$(LOG_GROUP_FILE)"; \
	echo "Endpoint Name: $$NAME"; \
	echo "Endpoint URL : $$URL"; \
	echo "Log Group    : $$LG"; \
	echo "Export: export ENDPOINT_NAME=$$NAME"

print_endpoint:
	@test -f "$(ENDPOINT_NAME_FILE)" || (echo "No $(ENDPOINT_NAME_FILE). Run 'make deploy_full' first." && exit 1)
	@echo -n "Endpoint Name: "; cat "$(ENDPOINT_NAME_FILE)"
	@echo -n "Endpoint URL : "; cat "$(ENDPOINT_URL_FILE)" || true

print_logs:
	@test -f "$(LOG_GROUP_FILE)" || (echo "No $(LOG_GROUP_FILE). Run 'make deploy_full' first." && exit 1)
	@echo -n "Log Group: "; cat "$(LOG_GROUP_FILE)"

# =================== RUNTIME UTILS ===================
wait:
	aws sagemaker wait endpoint-in-service --region "$(REGION)" --endpoint-name "$$(cat $(ENDPOINT_NAME_FILE) 2>/dev/null || echo $(ENDPOINT_NAME))" $(CLI_PROFILE)

invoke:
	@TMP=$$(mktemp); \
	aws sagemaker-runtime invoke-endpoint \
	  --region "$(REGION)" \
	  --endpoint-name "$$(cat $(ENDPOINT_NAME_FILE) 2>/dev/null || echo $(ENDPOINT_NAME))" \
	  --content-type application/json \
	  --accept application/json \
	  --cli-binary-format raw-in-base64-out \
	  --body '[[1,1],[2,1],[5,3]]' \
	  $$TMP $(CLI_PROFILE) >/dev/null && \
	echo -n "Response: " && cat $$TMP && echo && rm -f $$TMP

describe:
	aws sagemaker describe-endpoint --region "$(REGION)" --endpoint-name "$$(cat $(ENDPOINT_NAME_FILE) 2>/dev/null || echo $(ENDPOINT_NAME))" $(CLI_PROFILE) \
	  --query '{Status:EndpointStatus,Name:EndpointName,Config:EndpointConfigName}'
	@echo
	aws sagemaker describe-endpoint-config --region "$(REGION)" --endpoint-config-name "$(CFG_NAME)" $(CLI_PROFILE) \
	  --query '{Name:EndpointConfigName,Variants:ProductionVariants}'

logs:
	@test -f "$(LOG_GROUP_FILE)" || (echo "No $(LOG_GROUP_FILE). Run 'make deploy_full' first." && exit 1)
	@LG=$$(cat "$(LOG_GROUP_FILE)"); \
	echo "Tailing last 200 log lines from $$LG (Ctrl-C to stop)..."; \
	aws logs describe-log-streams --region "$(REGION)" --log-group-name $$LG --order-by LastEventTime --descending --max-items 1 $(CLI_PROFILE) \
	| jq -r '.logStreams[0].logStreamName' \
	| xargs -I{} aws logs get-log-events --region "$(REGION)" --log-group-name $$LG --log-stream-name {} --limit 200 $(CLI_PROFILE) \
	| jq -r '.events[].message'

cleanup:
	@echo "Deleting CloudFormation stack $(STACK_NAME)..."
	- aws cloudformation delete-stack \
	    --stack-name "$(STACK_NAME)" \
	    --region "$(REGION)" \
	    $(CLI_PROFILE) || true
	@echo "Waiting for stack deletion..."
	- aws cloudformation wait stack-delete-complete \
	    --stack-name "$(STACK_NAME)" \
	    --region "$(REGION)" \
	    $(CLI_PROFILE) || true
	@echo "Stack $(STACK_NAME) deleted."

# Optional: force-empty the versioned S3 bucket (use if deletion complains 'BucketNotEmpty')
nuke_bucket:
	@test -f "$(BUCKET_FILE)" || (echo "No $(BUCKET_FILE). Run 'make create_bucket' first, or set S3_BUCKET.'"; exit 1)
	@B=$$(cat "$(BUCKET_FILE)"); \
	echo "Hard-deleting ALL versions in s3://$$B ..."; \
	aws s3api list-object-versions --bucket "$$B" $(CLI_PROFILE) --output json \
	| jq -r '.Versions[]?, .DeleteMarkers[]? | [.Key, .VersionId] | @tsv' \
	| while IFS=$$'\t' read -r k v; do \
	    aws s3api delete-object --bucket "$$B" --key "$$k" --version-id "$$v" $(CLI_PROFILE) >/dev/null; \
	  done; \
	echo "Bucket emptied."
clean: stop
	rm -f "$(MODEL_TAR)" "$(ART_DIR)/model.joblib"
