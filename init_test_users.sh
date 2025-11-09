#!/bin/bash
set -euo pipefail

API=${API:-http://localhost:8080}
PASS="123456"
COUNT=${1:-20}

> user_ids.txt
> tokens.txt

echo "Generating $COUNT test users..."

for i in $(seq -w 1 $COUNT); do
  first="Load"
  second="User_$i"

  # Register user
  id=$(curl -s -X POST "$API/user/register" \
    -H "Content-Type: application/json" \
    -d "{\"first_name\":\"$first\",\"second_name\":\"$second\",\"password\":\"$PASS\"}" \
    | jq -r '.user_id')

  if [ "$id" = "null" ] || [ -z "$id" ]; then
    echo "[$i] $second -> FAILED to register"
    continue
  fi

  echo "$id" >> user_ids.txt

  # Login to get token
  token=$(curl -s -X POST "$API/login" \
    -H "Content-Type: application/json" \
    -d "{\"id\":\"$id\",\"password\":\"$PASS\"}" | jq -r '.token')

  if [ "$token" = "null" ] || [ -z "$token" ]; then
    echo "[$i] $second -> $id (login failed)"
    continue
  fi

  echo "$token" >> tokens.txt
  echo "[$i] $second -> $id"
done

echo ""
echo "Generated users written to user_ids.txt"
echo "Tokens written to tokens.txt"
echo "Total users: $(wc -l < user_ids.txt)"
