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
