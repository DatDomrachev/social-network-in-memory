#!/usr/bin/env bash
set -euo pipefail

# === CONFIG ===
BASE_URL="http://localhost:8080"
USERS_FILE="user_ids.txt"
TOKENS_FILE="tokens.txt"
SCRIPT="dialog_benchmark.lua"
DURATION="60s"
THREADS=8
CONNECTIONS=200
OUTDIR="benchmarks"

mkdir -p "$OUTDIR"

echo "Starting full benchmark sequence"
echo "Parameters: -t${THREADS} -c${CONNECTIONS} -d${DURATION}"
echo

# helper
run_wrk() {
  local backend="$1"
  local outfile="${OUTDIR}/${backend}_$(date +%H%M%S).txt"

  echo "Running benchmark for backend: ${backend}"
  echo "    Output: ${outfile}"

  # Проверяем какое хранилище реально используется
  echo "Checking actual backend in use:"
  sudo docker compose exec dialog-service env | grep DIALOG_BACKEND || echo "DIALOG_BACKEND not set!"
  set +e
  sudo docker compose logs --tail=50 dialog-service | tail -n +1 | sed 's/^/LOG| /' | grep -F "Dialog Service" >/dev/null || echo "no 'Dialog Service' banner in last logs — continue"
  set -e

  # Тестовая отправка сообщения для проверки
  echo
  echo "Sending test message to verify storage is working..."
  USER1=$(head -n1 user_ids.txt)
  USER2=$(head -n2 user_ids.txt | tail -n1)
  TOKEN=$(head -n1 tokens.txt)

  TEST_MSG="Test message for ${backend} at $(date +%s)"
  curl -s -X POST "http://localhost:8080/dialog/${USER2}/send" \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Content-Type: application/json" \
    -d "{\"text\":\"${TEST_MSG}\"}" | jq .

  sleep 2

  # Проверяем что сообщение записалось
  if [ "$backend" = "postgres" ]; then
    echo "Checking Postgres for test message..."
    sudo docker exec social-network-postgres-master-1 psql -U user -d social_network -c \
      "SELECT COUNT(*) as messages_count FROM dialog_messages WHERE text LIKE '%Test message for postgres%';"
  elif [ "$backend" = "tarantool" ]; then
    echo "Checking Tarantool for test message..."
    sudo docker compose exec tarantool tarantool -e "
      local net=require('net.box'); local c=net.connect('app:app_pass@127.0.0.1:3301')
      local total=c:eval('return box.space.messages and box.space.messages:len() or 0'); print('Total messages:', total); c:close()
    " 2>&1 || echo "Failed to check Tarantool"
  fi

  echo
  echo "-------------------------------------------------"
  echo "Starting wrk benchmark..."
  echo "-------------------------------------------------"

  wrk -t${THREADS} -c${CONNECTIONS} -d${DURATION} --latency \
      -s "${SCRIPT}" "${BASE_URL}" -- "${USERS_FILE}" "${TOKENS_FILE}" \
      | tee "${outfile}"

  echo "-------------------------------------------------"
  echo "Benchmark completed!"

  # Показываем сколько записей после теста
  if [ "$backend" = "postgres" ]; then
    echo
    echo "Total messages in Postgres after benchmark:"
    sudo docker exec social-network-postgres-master-1 psql -U user -d social_network -c \
      "SELECT COUNT(*) as total_messages FROM dialog_messages;"
  elif [ "$backend" = "tarantool" ]; then
    echo
    echo "Total messages in Tarantool after benchmark:"
    sudo docker compose exec tarantool tarantool -e "
      local net=require('net.box'); local c=net.connect('app:app_pass@127.0.0.1:3301')
      local total=c:eval('return box.space.messages and box.space.messages:len() or 0'); print('Total messages:', total); c:close()
    " 2>&1 || echo "Failed to check Tarantool"
  fi

  echo
}

# SQL backend (Postgres)
echo "========================================="
echo "Switch to SQL backend (Postgres)"
echo "========================================="

# Записываем .env чтобы docker подхватил
echo "DIALOG_BACKEND=postgres" > .env
cat .env

# Останавивам сервис диалогов
echo
echo "Stopping dialog-service..."
sudo docker compose stop dialog-service

# Удаляем контейнер и пересобираем
echo "Removing dialog-service container..."
sudo docker compose rm -f dialog-service

echo "Starting dialog-service with Postgres backend..."
sudo docker compose up -d --build dialog-service

echo "Waiting for dialog-service to be ready (30s)..."
sleep 30

# Проверка здоровья
if sudo docker compose ps dialog-service | grep -q "healthy\|running"; then
  echo "Dialog service is running"
else
  echo "Warning: Dialog service may not be ready"
  sudo docker compose logs --tail=50 dialog-service
fi

run_wrk "postgres"

echo "Waiting 60s before next test for system stabilization..."
sleep 60

# Tarantool
echo "========================================="
echo "Switch to In-Memory backend (Tarantool)"
echo "========================================="

echo "DIALOG_BACKEND=tarantool" > .env
cat .env

echo
echo "Stopping dialog-service..."
sudo docker compose stop dialog-service

echo "Removing dialog-service container..."
sudo docker compose rm -f dialog-service

echo "Starting dialog-service with tarantool backend..."
sudo docker compose up -d --build tarantool dialog-service

echo "Waiting for services to be ready (30s)..."
sleep 30

if sudo docker compose ps tarantool | grep -q "healthy\|running"; then
  echo "Tarantool is running"
else
  echo "Warning: Tarantool may not be ready"
  sudo docker compose logs --tail=50 tarantool
fi

if sudo docker compose ps dialog-service | grep -q "healthy\|running"; then
  echo "Dialog service is running"
else
  echo "Warning: Dialog service may not be ready"
  sudo docker compose logs --tail=50 dialog-service
fi

run_wrk "tarantool"

echo "All benchmarks finished. Results stored in ${OUTDIR}/"
echo "Summary:"
ls -lh "${OUTDIR}/"
