#!/bin/sh
set -eu

s3() {
  curl --silent --show-error --max-time 15 \
    --aws-sigv4 "aws:amz:us-east-1:s3" \
    --user "${S3_BOOTSTRAP_KEY}:${S3_BOOTSTRAP_SECRET}" "$@"
}

for bucket in mimir tempo loki; do
  url="http://seaweedfs:8333/$bucket"
  status=$(s3 --head --output /dev/null --write-out '%{http_code}' "$url")
  case "$status" in
    200) printf '%s já existe\n' "$bucket" ;;
    404) s3 --fail-with-body --request PUT --data '' "$url"
         printf '%s criado\n' "$bucket" ;;
    *) printf 'S3 HEAD %s: HTTP %s\n' "$bucket" "$status" >&2
       exit 1 ;;
  esac
done
