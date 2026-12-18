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
