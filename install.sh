#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $EUID -ne 0 || ! -d /run/systemd/system ]] || ! command -v apt-get >/dev/null; then
  echo 'Запустите от root на Ubuntu 22.04+ или Debian 12+ с systemd.'
  exit 1
fi
echo 'Проверка текущего CLI:'
if command -v codex >/dev/null; then
  codex login status || true
else
  echo 'В PATH текущего пользователя Codex не найден.'
fi
if ! command -v npm >/dev/null; then
  apt-get update
  apt-get install -y --no-install-recommends npm ca-certificates
fi
home=/var/lib/watch-gt2
app=/opt/watch-gt2
if ! id watchgt2 >/dev/null 2>&1; then
  useradd --system --create-home --home-dir "$home" --shell /usr/sbin/nologin watchgt2
fi
[[ $(getent passwd watchgt2 | cut -d: -f6) == "$home" ]] || { echo 'Имя watchgt2 уже занято.'; exit 1; }
install -d -o watchgt2 -g "$(id -gn watchgt2)" -m 700 "$home"
install -d -m 755 "$app"
install -m 644 bot.mjs model.mjs format.mjs telegram.mjs pair.mjs test.mjs "$app/"
if [[ ! -e $app/prompt.txt ]]; then install -m 644 prompt.txt "$app/"; fi
install -m 644 watch-gt2.service /etc/systemd/system/
cd "$home"
as_bot() {
  runuser -u watchgt2 -- env -i HOME="$home" LANG=C.UTF-8 PATH="$home/runtime/node_modules/.bin:/usr/local/bin:/usr/bin:/bin" "$@"
}
as_bot mkdir -p runtime
if [[ ! -x runtime/node_modules/.bin/node || ! -x runtime/node_modules/.bin/codex ]]; then
  as_bot npm install --prefix "$home/runtime" --no-audit --no-fund node@22.24.0 @openai/codex@0.179.0
fi
as_bot node --test "$app/test.mjs"
echo 'Проверка входа для отдельного пользователя бота:'
if ! as_bot codex login status; then
  echo 'Откройте показанный адрес и подтвердите вход в свой ChatGPT.'
  as_bot codex login --device-auth
  as_bot codex login status
fi
if [[ ! -s .env || ${1:-} == --pair ]]; then
  read -rsp 'Токен нового бота от @BotFather (ввод скрыт): ' token
  echo
  systemctl stop watch-gt2.service 2>/dev/null || true
  printf '%s\n' "$token" | as_bot bash -c 'read -r BOT_TOKEN; export BOT_TOKEN; exec node /opt/watch-gt2/pair.mjs'
  unset token
fi
systemctl daemon-reload
systemctl enable watch-gt2.service
systemctl restart watch-gt2.service
sleep 2
systemctl is-active watch-gt2.service
echo 'Готово. Напишите боту /test и сверните Telegram.'
