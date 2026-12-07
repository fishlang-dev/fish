
export async function* lines(): AsyncGenerator<string> {
  while (true) {
    const line = await readLine();
    if (line === null) return;
    yield line;
  }
}

export async function bytes(): Promise<u8[]> {
  const all = await spawnBlocking(() => __stdinTake(1));
  if (all === null) return [];
  return all;
}

export async function text(): Promise<string> {
  const all = await bytes();
  return new TextDecoder().decode(all);
}
