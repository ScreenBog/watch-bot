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
