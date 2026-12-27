export async function say(n: i64): Promise<i64> {
  console.log("say", n);
  await sleep(1);
  return n;
}
