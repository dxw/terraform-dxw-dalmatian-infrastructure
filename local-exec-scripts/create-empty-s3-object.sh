#!/bin/bash

# exit on failures
set -e
set -o pipefail

usage() {
  echo "Usage: $(basename "$0") [OPTIONS]" 1>&2
  echo "  -h   - help"
  echo "  -b   - Bucket"
  echo "  -k   - Key"
  exit 1
}

while getopts "b:k:h" opt; do
  case $opt in
    b)
      BUCKET=$OPTARG
      ;;
    k)
      KEY=$OPTARG
      ;;
    h)
      usage
      ;;
    *)
      usage
      ;;
  esac
done

if [[
  -z "$BUCKET" ||
  -z "$KEY"
]]
then
  usage
fi

if HEAD_OBJECT_OUTPUT="$(aws s3api head-object --bucket "$BUCKET" --key "$KEY" 2>&1)"
then
    echo "==> File already exists in S3 bucket, skipping creation"
else
    # Only a definite 404 means the file is missing. Anything else (access denied,
    # throttling, no network) could hide a live file, which this would overwrite
    case "$HEAD_OBJECT_OUTPUT" in
      *"(404)"*)
        # No --body is a zero-byte object
        aws s3api put-object --bucket "$BUCKET" --key "$KEY"
        echo "==> Empty file created in S3 bucket"
        ;;
      *)
        echo "==> Could not check for $KEY in S3 bucket $BUCKET:" 1>&2
        echo "$HEAD_OBJECT_OUTPUT" 1>&2
        exit 1
        ;;
    esac
fi
