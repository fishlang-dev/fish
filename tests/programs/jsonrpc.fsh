// case: jsonrpc_handle
// expect: {"jsonrpc":"2.0","result":3,"id":1}
// expect: {"jsonrpc":"2.0","result":"x-y","id":"s"}
// expect: -32602
// expect: {"jsonrpc":"2.0","error":{"code":-32601,"message":"Method not found"},"id":3}
// expect: {"jsonrpc":"2.0","error":{"code":-32000,"message":"nope","data":{"why":1}},"id":4}
// expect: {"jsonrpc":"2.0","error":{"code":-32700,"message":"Parse error"},"id":null}
// expect: {"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request"},"id":null}
// expect: [{"jsonrpc":"2.0","result":2,"id":5}]
// expect: null
// expect: {"jsonrpc":"2.0","error":{"code":-32600,"message":"Invalid Request"},"id":6}
// A server answers requests with their method's typed result or a JSON-RPC error, answers a
// batch with an array, and notifications with nothing.
import { RpcServer, RpcError } from "std:jsonrpc";
type Add = { a: i64; b: i64 };
async function main(): Promise<void> {
  let rpc = new RpcServer();
  rpc.method("add", async (p: Add): Promise<i64 | RpcError> => p.a + p.b);
  rpc.method("join", async (p: string[]): Promise<string | RpcError> => p.join("-"));
  rpc.method("fail", async (p: Add): Promise<i64 | RpcError> => new RpcError(-32000, "nope", '{"why":1}'));
  const messages = [
    '{"jsonrpc":"2.0","method":"add","params":{"a":1,"b":2},"id":1}',
    '{"jsonrpc":"2.0","method":"join","params":["x","y"],"id":"s"}',
    '{"jsonrpc":"2.0","method":"add","params":{"a":"x"},"id":2}',
    '{"jsonrpc":"2.0","method":"nope","id":3}',
    '{"jsonrpc":"2.0","method":"fail","params":{"a":1,"b":2},"id":4}',
    '{bad',
    '[]',
    '[{"jsonrpc":"2.0","method":"add","params":{"a":1,"b":1},"id":5},{"jsonrpc":"2.0","method":"add","params":{"a":1,"b":1}}]',
    '{"jsonrpc":"2.0","method":"add","params":{"a":1,"b":1}}',
    '{"jsonrpc":"1.0","method":"add","id":6}',
  ];
  for (const m of messages) {
    const answer = await rpc.handle(m.clone());
    if (answer !== null && answer.includes("-32602")) console.log("-32602");
    else console.log(answer);
  }
}
// case: jsonrpc_http_websocket
// expect: 42
// expect: -32000 nope {"why":1}
// expect: -32601 Method not found
// expect: a-b
// expect: 5
// A client calls a server's methods over HTTP and over a WebSocket, with typed params and
// results, and gets a server's error as an RpcError.
import { RpcServer, RpcClient, RpcError } from "std:jsonrpc";
type Add = { a: i64; b: i64 };
async function main(): Promise<void> throws RpcError | IoError {
  let rpc = new RpcServer();
  rpc.method("add", async (p: Add): Promise<i64 | RpcError> => p.a + p.b);
  rpc.method("join", async (p: string[]): Promise<string | RpcError> => p.join("-"));
  rpc.method("fail", async (p: Add): Promise<i64 | RpcError> => new RpcError(-32000, "nope", '{"why":1}'));
  let app = new Router();
  app.post("/rpc", rpc.handler());
  const ws = rpc.clone();
  app.ws("/ws", async (socket, req) => {
    await ws.serveWebSocket(socket);
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const base = "127.0.0.1:" + String(server.port);
  const client = RpcClient.http("http://" + base + "/rpc");
  const sum: i64 = await client.call<Add, i64>("add", { a: 20, b: 22 });
  console.log(sum);
  await client.notify<Add>("add", { a: 1, b: 1 });
  for (const method of ["fail", "missing"]) {
    try {
      const never: i64 = await client.call<Add, i64>(method, { a: 1, b: 1 });
      console.log(never);
    } catch (e) {
      if (e instanceof RpcError) console.log(e.code, e.message + (e.data.length > 0 ? " " + e.data : ""));
    }
  }
  let socket = await RpcClient.webSocket("ws://" + base + "/ws");
  const parts: string[] = ["a", "b"];
  const joined: string = await socket.call<string[], string>("join", parts);
  console.log(joined);
  const five: i64 = await socket.call<Add, i64>("add", { a: 2, b: 3 });
  console.log(five);
  socket.close();
  server.stop();
}
// case: jsonrpc_stdio
// stdin: "{\"jsonrpc\":\"2.0\",\"method\":\"add\",\"params\":{\"a\":1,\"b\":2},\"id\":1}\n\n{\"jsonrpc\":\"2.0\",\"method\":\"add\",\"params\":{\"a\":1,\"b\":2}}\n{\"jsonrpc\":\"2.0\",\"method\":\"add\",\"params\":[1],\"id\":2}\n"
// expect: {"jsonrpc":"2.0","result":3,"id":1}
// expect: {"jsonrpc":"2.0","error":{"code":-32602,"message":"Invalid params","data":"expected object at $"},"id":2}
// A server reads one message per line of standard input and answers each request on a line of
// standard output.
import { RpcServer, RpcError } from "std:jsonrpc";
type Add = { a: i64; b: i64 };
async function main(): Promise<void> {
  let rpc = new RpcServer();
  rpc.method("add", async (p: Add): Promise<i64 | RpcError> => p.a + p.b);
  await rpc.serveStdio();
}
