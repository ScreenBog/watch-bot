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
