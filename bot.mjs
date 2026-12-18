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
