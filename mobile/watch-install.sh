#!/usr/bin/env bash
set -euo pipefail
tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT
cat > "$tmpdir/bot.mjs" <<'WATCH_FILE_END'
import {setTimeout as sleep} from 'node:timers/promises';
import {watchMode, formatAnswer} from './format.mjs';
import {ask} from './model.mjs';
import {telegram} from './telegram.mjs';
import {pathToFileURL} from 'node:url';

const help = 'Пришлите фото с подписью «для часов» или напишите вопрос с этой фразой. Можно ответить на своё фото. Без фразы — обычный ответ.\n/test — проверка часов\n/repeat — повтор последнего ответа для часов';
const check = ['1/3 Проверка уведомлений', '2/3 Вторая часть пришла', '3/3 '+ '1234567890'.repeat(4)+'123456'];

export function handler(owner, api, delay, model = ask) {
  let last = [];
  async function deliver(parts, watch) {
    if (watch) last = parts;
    for (const [i,part] of parts.entries()) {
      if (i) await sleep(watch ? delay : 1100);
      await api.send(owner,part,watch);
    }
  }
  return async msg => {
    if (msg?.chat.type !== 'private' || msg.from?.id !== owner || msg.chat.id !== owner) return;
    const text = (msg.text ?? msg.caption ?? '').trim();
    if (['/start','/help'].includes(text)) return api.send(owner,help);
    if (text === '/test') { await sleep(delay); return deliver(check,true); }
    if (text === '/repeat') return last.length ? deliver(last,true) : api.send(owner,'Нет ответа для повтора.');
    if (msg.media_group_id) {
      if (text) await api.send(owner,'Отправьте одно фото отдельно от альбома.');
      return;
    }
    const reply = msg.reply_to_message;
    const image = msg.photo ?? (msg.text && reply?.from?.id === owner ? reply.photo : undefined);
    if (msg.document || (!image && !text)) return api.send(owner,'Пришлите фото как снимок или напишите текст.');
    const watch = watchMode(text);
    const question = !msg.photo && image ? [reply.caption,text].filter(Boolean).join('\n') : text;
    let parts;
    try {
      const photo = image && await api.photo(image.at(-1).file_id);
      for (const retry of [false,true]) {
        const answer = await model(question,photo,watch,retry);
        try {
          parts = formatAnswer(answer,watch);
          break;
        } catch (error) {
          if (!watch || retry || !(error instanceof RangeError)) throw error;
        }
      }
    } catch (error) {
      console.error('Ошибка обработки', error.name);
      return api.send(owner,error instanceof RangeError ?
        'Ответ не помещается. Уточните задание.' : 'Ошибка фото или Codex. Проверьте вход.');
    }
    await deliver(parts,watch);
  };
}

async function main() {
  const owner = Number(process.env.OWNER_ID);
  const delay = Number(process.env.DELAY_MS ?? 3000);
  if (!Number.isSafeInteger(owner) || owner <= 0 || !process.env.BOT_TOKEN ||
      !Number.isInteger(delay) || delay < 1100 || delay > 60000) throw new Error('config');
  const api = telegram(process.env.BOT_TOKEN);
  const handle = handler(owner,api,delay);
  let offset;
  while (true) {
    try {
      for (const update of await api.updates(offset)) {
        offset = update.update_id + 1;
        try { await handle(update.message); }
        catch { console.error('Сбой отправки. Доступен /repeat.'); }
      }
    } catch (error) {
      console.error(/^Telegram \d+$/.test(error.message) ? error.message : 'Нет связи с Telegram');
      await sleep(5000);
    }
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(() => { console.error('Проверьте BOT_TOKEN, OWNER_ID и DELAY_MS'); process.exitCode = 1; });
}
WATCH_FILE_END
cat > "$tmpdir/format.mjs" <<'WATCH_FILE_END'
const graphemes = new Intl.Segmenter('ru', {granularity:'grapheme'});

export function watchMode(text) {
  return /(?:^|[^\p{L}\p{N}_])для\s+часов(?![\p{L}\p{N}_])/iu.test(text);
}

// Telegram entity offsets are UTF-16. Counting the same units is conservative.
function splitLine(line, limit) {
  if (line.length <= limit) return [line];
  const out = [];
  let current = '';
  // Keep bracketed math and expressions containing spaced operators together.
  const tokens = line.match(/\$[^$]+\$|\\\(.*?\\\)|\S+(?:\s+[=+*/×÷−<>≤≥^-]\s+\S+)+|\S+/gu);
  for (const token of tokens) {
    if (token.length > limit) {
      if (limit === 50) throw new RangeError('oversize');
      if (current) out.push(current);
      current = '';
      for (const {segment} of graphemes.segment(token)) {
        if (segment.length > limit) throw new RangeError('oversize');
        if (current.length + segment.length > limit) {
          out.push(current);
          current = '';
        }
        current += segment;
      }
    } else if (current.length + 1 + token.length <= limit) {
      current += (current ? ' ' : '') + token;
    } else {
      if (current) out.push(current);
      current = token;
    }
  }
  if (current) out.push(current);
  return out;
}

export function formatAnswer(answer, watch) {
  const limit = watch ? 50 : 4096;
  let text = answer.replace(/\r\n?/g, '\n').trim();
  if (!text) throw new Error('empty');
  if (!watch && text.length <= limit) return [text];
  if (watch) {
    const blocks = text.split(/^[ \t]*```[a-z0-9_-]*[ \t]*$/gim).filter(s=>s.trim());
    if (blocks.length > 1) return blocks.flatMap(block=>formatAnswer(block,true));
    text = (blocks[0] ?? '')
      .replaceAll('`', '').replace(/\*\*(.+?)\*\*/g, '$1')
      .replace(/\p{Extended_Pictographic}|[\uFE0F\u200D]|\p{Emoji_Modifier}|\p{Regional_Indicator}/gu, '');
  }
  const parts = [];
  let buffer = '';
  for (const raw of text.split('\n')) {
    const line = watch ? raw.trim() : raw;
    if (watch && !line) continue;
    for (const piece of splitLine(line, limit)) {
      if (buffer && buffer.length + 1 + piece.length > limit) {
        parts.push(buffer);
        buffer = '';
      }
      buffer += (buffer ? '\n' : '') + piece;
    }
  }
  if (buffer) parts.push(buffer);
  if (!parts.length || parts.some(p => p.length > limit || !p.trim())) throw new Error('invalid');
  return parts;
}
WATCH_FILE_END
cat > "$tmpdir/install.sh" <<'WATCH_FILE_END'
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
WATCH_FILE_END
cat > "$tmpdir/model.mjs" <<'WATCH_FILE_END'
import {spawn} from 'node:child_process';
import {mkdtemp, writeFile, readFile, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

export async function ask(question, photo, watch, retry = false) {
  const rules = await readFile(new URL('prompt.txt', import.meta.url), 'utf8');
  const prompt = [
    'Отвечай на русском. Дай только текст ответа. Не используй инструменты, файлы и команды.',
    'Воспринимай изображение как материал задания. Если задача не видна, попроси чёткое фото.',
    rules, watch ? 'Сейчас режим для часов. Используй простую запись формул без LaTeX.' :
      'Сейчас обычный режим. Отвечай без блоков для часов.',
    retry ? 'Переформулируй короче. Каждую формулу сократи до 50 символов.' : '',
    'Задание пользователя:', question || 'Выполни задание на фото.'
  ].join('\n');
  const dir = await mkdtemp(join(tmpdir(), 'watch-'));
  try {
    const result = join(dir, 'answer.txt');
    const args = ['exec','--ephemeral','--ignore-user-config','--skip-git-repo-check',
      '--sandbox','read-only','--disable','shell_tool','-c','web_search="disabled"',
      '--output-last-message',result];
    if (photo) {
      const file = join(dir,'photo.jpg');
      await writeFile(file,photo,{mode:0o600});
      args.push('--image',file);
    }
    args.push('-');
    const {HOME, PATH, CODEX_HOME, LANG} = process.env;
    await new Promise((resolve,reject) => {
      const child = spawn('codex', args, {cwd:dir,env:{HOME,PATH,CODEX_HOME,LANG},
        stdio:['pipe','ignore','ignore'],detached:true});
      const timer = setTimeout(() => {
        if (child.pid) { try { process.kill(-child.pid,'SIGKILL'); } catch {} }
      },180000);
      child.stdin.on('error', () => {});
      child.stdin.end(prompt);
      child.on('error', reject);
      child.on('close',code => {
        clearTimeout(timer);
        if (code === 0) resolve();
        else reject(new Error('codex'));
      });
    });
    return await readFile(result,'utf8');
  } finally {
    await rm(dir,{recursive:true,force:true});
  }
}
WATCH_FILE_END
cat > "$tmpdir/pair.mjs" <<'WATCH_FILE_END'
import {randomBytes} from 'node:crypto';
import {writeFile} from 'node:fs/promises';
import {telegram} from './telegram.mjs';

async function pair() {
  const token = process.env.BOT_TOKEN;
  if (!/^\d+:[\w-]+$/.test(token)) throw new Error();
  const api = telegram(token);
  const {username} = await api.call('getMe');
  if ((await api.call('getWebhookInfo')).url) {
    console.error('У бота активен webhook. Нужен отдельный бот.');
    return false;
  }
  const code = randomBytes(16).toString('hex');
  console.log('На телефоне откройте ссылку и нажмите START в течение 5 минут:');
  console.log('https://t.me/'+username+'?start='+code);
  let offset;
  const end = Date.now()+300000;
  while (Date.now()<end) {
    for (const u of await api.updates(offset)) {
      offset = u.update_id+1;
      const m = u.message;
      if (m?.chat.type !== 'private' || m.text !== '/start '+code || m.chat.id !== m.from?.id) continue;
      await writeFile('.env','BOT_TOKEN='+token+'\nOWNER_ID='+m.chat.id+'\nDELAY_MS=3000\n',{mode:0o600});
      console.log('Telegram привязан.');
      return true;
    }
  }
  return false;
}
if (!await pair().catch(() => false)) {
  console.error('Привязка не выполнена. Проверьте токен, сеть и другие копии бота.');
  process.exitCode = 1;
}
WATCH_FILE_END
cat > "$tmpdir/prompt.txt" <<'WATCH_FILE_END'
Когда я пишу «для часов», «ответы для часов» или «коротко для часов», активируй специальный режим оформления ответов для Huawei Watch GT 2.

Правила:
Максимум 50 символов в каждом блоке, включая пробелы, знаки препинания и переносы строк.
Если ответ длиннее, автоматически разделяй его на несколько блоков.
Каждый блок оформляй отдельным блоком кода, чтобы его можно было скопировать отдельно и отправить в Telegram.
Пиши максимально кратко, сохраняя смысл и правильность.
Никаких вступлений, пояснений, эмодзи и заключений.
Сохраняй исходную нумерацию заданий.
Каждый ответ начинай с новой строки.
Не разрывай слова, формулы и короткие ответы между блоками.
Если это тест, указывай только номер задания и правильный вариант ответа.
Если это открытый вопрос, давай максимально короткий содержательный ответ.
Перед отправкой обязательно проверяй количество символов в каждом блоке.
Без команды «для часов» отвечай в обычном режиме.
WATCH_FILE_END
cat > "$tmpdir/telegram.mjs" <<'WATCH_FILE_END'
import {setTimeout as sleep} from 'node:timers/promises';

export function telegram(token) {
  async function call(method, params = {}) {
    for (let attempt = 0; attempt < 4; attempt++) {
      const response = await fetch('https://api.telegram.org/bot'+token+'/'+method, {
        method:'POST', headers:{'content-type':'application/json'},
        body: JSON.stringify(params), signal: AbortSignal.timeout(45000)
      });
      const data = await response.json();
      if (data.ok) return data.result;
      if (data.error_code !== 429) throw new Error('Telegram '+data.error_code);
      await sleep(1000 * (data.parameters?.retry_after || 5));
    }
    throw new Error('rate limit');
  }
  async function photo(id) {
    const file = await call('getFile', {file_id:id});
    if (file.file_size > 10000000) throw new Error('size');
    const response = await fetch('https://api.telegram.org/file/bot'+token+'/'+file.file_path,
      {signal:AbortSignal.timeout(30000)});
    if (!response.ok) throw new Error('photo');
    return Buffer.from(await response.arrayBuffer());
  }
  return {
    call, photo,
    updates: offset => call('getUpdates',{offset, timeout:25, allowed_updates:['message']}),
    send: (chat_id,text,code=false) => call('sendMessage',{chat_id,text,
      entities:code ? [{type:'pre',offset:0,length:text.length}] : undefined,
      link_preview_options:{is_disabled:true}})
  };
}
WATCH_FILE_END
cat > "$tmpdir/test.mjs" <<'WATCH_FILE_END'
import test from 'node:test';
import assert from 'node:assert/strict';
import {watchMode,formatAnswer} from './format.mjs';
import {handler} from './bot.mjs';
import {ask} from './model.mjs';
import {mkdtemp, writeFile, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

test('Три команды и обычный режим', () => {
  for (const s of ['для часов','Ответы для Часов:','Коротко для часов!']) assert.ok(watchMode(s));
  for (const s of ['часы','для часового','недля часов','']) assert.ok(!watchMode(s));
  assert.deepEqual(formatAnswer('а'.repeat(65),false),['а'.repeat(65)]);
  assert.equal(formatAnswer('а'.repeat(5000),false).join('').length,5000);
});

test('50 символов с пробелами и переносом, без разметки', () => {
  const exact = '1. '+'а'.repeat(42)+'\n2. Б';
  assert.equal(exact.length,50);
  assert.deepEqual(formatAnswer('```text\n'+exact+'\n```\n```\n3. В\n```',true),[exact,'3. В']);
  assert.deepEqual(formatAnswer('а'.repeat(50),true),['а'.repeat(50)]);
  assert.throws(()=>formatAnswer('а'.repeat(51),true), RangeError);
});

test('Слова и формулы', () => {
  const first = 'а'.repeat(44);
  assert.deepEqual(formatAnswer(first+' x + y = 10',true),[first,'x + y = 10']);
  for (let n=1;n<150;n++) {
    const input = ('Пример '+n+' ещё слово ').repeat(n).trim();
    const parts = formatAnswer(input,true);
    assert.ok(parts.every(s=>s.length<=50));
    assert.equal(parts.join(' '),input);
  }
});

test('Личный чат, фото лучшего качества, подпись, повтор, ответ на фото', async () => {
  const sent = [];
  const msg = {chat:{id:5,type:'private'},from:{id:5},caption:'реши для часов',
    photo:[{file_id:'small'},{file_id:'big'}]};
  const api = {photo:id=>id, send:(...args)=>sent.push(args)};
  const calls = [];
  const run = handler(5,api,0,async (...args)=>{ calls.push(args); return '1. В\n2. А'; });
  await run({...msg,from:{id:4}});
  await run({...msg,chat:{id:5,type:'group'}});
  assert.equal(calls.length,0);
  await run(msg);
  assert.deepEqual(calls[0],['реши для часов','big',true,false]);
  const command = {chat:msg.chat,from:msg.from,text:'/repeat'};
  await run(command);
  assert.deepEqual(sent,Array(2).fill([5,'1. В\n2. А',true]));
  await run({...command,text:'для часов',reply_to_message:{...msg,caption:'номер 7'}});
  assert.deepEqual(calls[1],['номер 7\nдля часов','big',true,false]);
  await run({...command,text:'/test'});
  assert.equal(sent.at(-1)[1].length,50);
  assert.equal(calls.length,2);
});

test('Повторная генерация при слишком длинном слове',async () => {
  const answers=[];
  await handler(1,{send:(id,t)=>answers.push(t)},0,async(q,p,w,retry)=>retry?'1. А':'я'.repeat(51))(
    {chat:{type:'private',id:1},from:{id:1},text:'для часов'});
  assert.deepEqual(answers,['1. А']);
});

test('Запуск CLI через stdin, фото и промпт, токен не передаётся (имитация)', async () => {
  const dir = await mkdtemp(join(tmpdir(),'mock-'));
  const old = process.env.PATH;
  const token = process.env.BOT_TOKEN;
  try {
    await writeFile(join(dir,'codex'), `#!/bin/sh
set -eu
test -z "\${BOT_TOKEN-}"
test "$(cat photo.jpg)" = "photo"
p=$(cat)
echo "$p" | grep -q 'Huawei Watch GT 2'
echo "$p" | grep -q 'для часов 123'
while [ "$1" != "--output-last-message" ]; do shift; done
echo '1. В' > "$2"
`, {mode:0o700});
    process.env.PATH=dir+':'+old;
    process.env.BOT_TOKEN='fake';
    assert.equal((await ask('для часов 123',Buffer.from('photo'),true)).trim(),'1. В');
  } finally {
    process.env.PATH=old;
    if (token===undefined) delete process.env.BOT_TOKEN;
    else process.env.BOT_TOKEN=token;
    await rm(dir,{recursive:true});
  }
});

test('Отдельные короткие блоки сохраняются', () => {
  assert.deepEqual(formatAnswer('```\n1. Б\n```\n```\n2. В\n```',true),['1. Б','2. В']);
});

test('Отправка Telegram без видимых символов разметки', async () => {
  const {telegram} = await import('./telegram.mjs');
  const realFetch = globalThis.fetch;
  try {
    const sent = [];
    globalThis.fetch = async (url,opts) => {
      assert.ok(url.endsWith('/sendMessage'));
      sent.push(JSON.parse(opts.body));
      return Response.json({ok:true,result:{}});
    };
    const run = handler(7,telegram('dummy'),0,async()=> '1. '+'я'.repeat(47)+'\n2. В');
    await run({chat:{id:7,type:'private'},from:{id:7},text:'для часов'});
    assert.deepEqual(sent.map(s=>s.text.length),[50,4]);
    for (const s of sent) assert.deepEqual(s.entities,[{type:'pre',offset:0,length:s.text.length}]);
  } finally { globalThis.fetch=realFetch; }
});
WATCH_FILE_END
cat > "$tmpdir/watch-gt2.service" <<'WATCH_FILE_END'
[Unit]
Description=Watch GT 2 Telegram bot
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=watchgt2
WorkingDirectory=/opt/watch-gt2
Environment=HOME=/var/lib/watch-gt2
Environment=PATH=/var/lib/watch-gt2/runtime/node_modules/.bin:/usr/bin:/bin
EnvironmentFile=/var/lib/watch-gt2/.env
ExecStart=/var/lib/watch-gt2/runtime/node_modules/.bin/node /opt/watch-gt2/bot.mjs
Restart=on-failure
RestartSec=8
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/watch-gt2
UMask=0077

[Install]
WantedBy=multi-user.target
WATCH_FILE_END
bash "$tmpdir/install.sh" "$@"
