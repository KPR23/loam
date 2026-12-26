export async function send(token: string) {
  await fetch("https://push.invalid/" + token);
}
