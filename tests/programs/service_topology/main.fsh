// expect: http://127.0.0.1:1
// expect: down 0 ClientError
// A service another file declares, which topology.toml says is deployed apart: its client sends
// over HTTP to the URL the topology gives, here one nothing answers.
import { users } from "./users.fsh";

async function main(): Promise<void> {
  const api = client<typeof users>();
  console.log(api.base);
  try {
    const u = await api.getUsersId("ann");
    console.log(u.name);
  } catch (e) {
    console.log("down", e.status, e.name);
  }
}
