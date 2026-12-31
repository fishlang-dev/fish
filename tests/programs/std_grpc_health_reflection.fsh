// std:grpc: standard grpc.health.v1.Health service (Check, Watch, shutdown drain) and
// opt-in grpc.reflection.v1 / v1alpha ServerReflection.
// case: grpc_health_check_and_shutdown
// expect: wire: [] 0a03737663 0801 0802 0803 []
// expect: overall: 1
// expect: greeter: 1
// expect: greeter after setHealth: 2
// expect: greeter restored: 1
// expect: unknown: 5
// expect: watch: 1 2
// expect: watchers after cancel: 0
// expect: after shutdown overall: 2
// expect: after shutdown greeter: 2
import {
  message,
  service,
  GrpcError,
  GrpcServer,
  HealthCheckRequest,
  HealthCheckResponse,
  HealthClient,
  ServingStatus,
} from "std:grpc";

@message
class HelloRequest {
  name: string = "";
}

@message
class HelloReply {
  message: string = "";
}

@service("helloworld.Greeter")
interface Greeter {
  sayHello(req: HelloRequest): Promise<HelloReply>;
}

class MyGreeter {
  async sayHello(req: HelloRequest): Promise<HelloReply> {
    let r = new HelloReply();
    r.message = "hello " + req.name;
    return r;
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  // Verify protobuf wire encoding for HealthCheckRequest and HealthCheckResponse.
  const emptyReqHex =
    new HealthCheckRequest("").toBinary().length === 0 ? "[]" : "bad";
  const svcReqHex = new HealthCheckRequest("svc").toBinary().toHex();
  const servingHex = new HealthCheckResponse(ServingStatus.SERVING)
    .toBinary()
    .toHex();
  const notServingHex = new HealthCheckResponse(ServingStatus.NOT_SERVING)
    .toBinary()
    .toHex();
  const svcUnknownHex = new HealthCheckResponse(ServingStatus.SERVICE_UNKNOWN)
    .toBinary()
    .toHex();
  const unknownHex =
    new HealthCheckResponse(ServingStatus.UNKNOWN).toBinary().length === 0
      ? "[]"
      : "bad";
  console.log(
    "wire:",
    emptyReqHex,
    svcReqHex,
    servingHex,
    notServingHex,
    svcUnknownHex,
    unknownHex,
  );

  const server = new GrpcServer();
  server.add(greeterService(new MyGreeter()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());
  const health = new HealthClient(url);

  // Overall server health ("") defaults to SERVING.
  const overall = await health.check(new HealthCheckRequest(""));
  console.log("overall:", overall.status);

  // Registered service defaults to SERVING.
  const greeter = await health.check(
    new HealthCheckRequest("helloworld.Greeter"),
  );
  console.log("greeter:", greeter.status);

  // Transition named service to NOT_SERVING and back to SERVING.
  server.setHealth("helloworld.Greeter", ServingStatus.NOT_SERVING);
  const notServing = await health.check(
    new HealthCheckRequest("helloworld.Greeter"),
  );
  console.log("greeter after setHealth:", notServing.status);

  server.setHealth("helloworld.Greeter", ServingStatus.SERVING);
  const restored = await health.check(
    new HealthCheckRequest("helloworld.Greeter"),
  );
  console.log("greeter restored:", restored.status);

  // Unknown service returns gRPC NOT_FOUND (5).
  let unknownCode: i64 = 0;
  try {
    await health.check(new HealthCheckRequest("does.not.Exist"));
  } catch (e) {
    if (e instanceof GrpcError) unknownCode = e.code;
  }
  console.log("unknown:", unknownCode);

  // Watch streams initial status and subsequent transitions until cancelled.
  const watchCtrl = new AbortController();
  const watchSeen = shared({ values: new Lock<i64[]>([]) });
  const watchSeenClone = watchSeen.clone();
  const watchUrl = url;
  const watchTask = spawn(async () => {
    const wc = new HealthClient(watchUrl);
    const watchReq = new HealthCheckRequest("helloworld.Greeter");
    try {
      for await (const resp of wc.watch(watchReq, {
        signal: watchCtrl.signal,
      })) {
        const s = resp.status;
        watchSeenClone.values.update((vs) => {
          vs.push(s);
        });
        if (s === ServingStatus.NOT_SERVING) {
          watchCtrl.abort();
          break;
        }
      }
    } catch (e) {}
  });
  for (let i = 0; i < 100; i++) {
    const n = watchSeen.values.update((vs) => vs.length as i64);
    if (n >= 1) break;
    await sleep(5);
  }
  server.setHealth("helloworld.Greeter", ServingStatus.NOT_SERVING);
  await watchTask;
  const watched = watchSeen.values.update((vs) => vs.clone());
  console.log("watch:", watched[0], watched[1]);

  // Open a second watcher and cancel immediately after the initial frame (suspended at yield),
  // then verify all watchers are cleaned up and subsequent setHealth calls succeed.
  const watchCtrl2 = new AbortController();
  const watchUrl2 = url;
  const watchTask2 = spawn(async () => {
    const wc = new HealthClient(watchUrl2);
    const req2 = new HealthCheckRequest("helloworld.Greeter");
    try {
      for await (const _resp of wc.watch(req2, { signal: watchCtrl2.signal })) {
        watchCtrl2.abort();
        break;
      }
    } catch (e) {}
  });
  await watchTask2;
  for (let i = 0; i < 100 && server.health.watcherCount() > 0; i++)
    await sleep(10);
  console.log("watchers after cancel:", server.health.watcherCount());

  // Restore SERVING, then trigger graceful shutdown: both "" and named service flip to NOT_SERVING.
  server.setHealth("helloworld.Greeter", ServingStatus.SERVING);
  server.shutdown();
  const afterOverall = await health.check(new HealthCheckRequest(""));
  const afterGreeter = await health.check(
    new HealthCheckRequest("helloworld.Greeter"),
  );
  console.log("after shutdown overall:", afterOverall.status);
  console.log("after shutdown greeter:", afterGreeter.status);

  stop.abort();
  await srv;
}
// case: grpc_reflection_disabled_by_default
// expect: v1 unimplemented: 12
// expect: v1alpha unimplemented: 12
import { GrpcError, GrpcServer, ServerReflectionClient } from "std:grpc";

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer();
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  let v1Code: i64 = 0;
  try {
    const c1 = new ServerReflectionClient(url);
    await c1.listServices();
  } catch (e) {
    if (e instanceof GrpcError) v1Code = e.code;
  }
  console.log("v1 unimplemented:", v1Code);

  let v1aCode: i64 = 0;
  try {
    const c1a = new ServerReflectionClient(url, { v1alpha: true });
    await c1a.listServices();
  } catch (e) {
    if (e instanceof GrpcError) v1aCode = e.code;
  }
  console.log("v1alpha unimplemented:", v1aCode);

  stop.abort();
  await srv;
}
// case: grpc_reflection_enabled
// expect: has services: true true true true
// expect: file_by_filename: helloworld/greeter.proto helloworld Greeter SayHello LotsOfReplies true
// expect: messages: HelloRequest Meta HelloReply
// expect: symbol service: helloworld/greeter.proto
// expect: symbol method: helloworld/greeter.proto
// expect: symbol message: helloworld/greeter.proto
// expect: symbol nested leading dot: helloworld/greeter.proto
// expect: custom file: custom/extra.proto ExtraMsg
// expect: health file: grpc/health/v1/health.proto
// expect: unknown symbol: 5
// expect: unknown file: 5
// expect: v1alpha ok: true helloworld/greeter.proto
import {
  message,
  field,
  service,
  decodeFileDescriptorProto,
  encodeFileDescriptorProto,
  GrpcError,
  GrpcServer,
  ProtoFieldLabel,
  ProtoFieldType,
  ServerReflectionClient,
} from "std:grpc";

@message
class Meta {
  tag: string = "";
}

@message
class HelloRequest {
  name: string = "";
  @field(3) meta: Meta = new Meta();
}

@message
class HelloReply {
  message: string = "";
}

@service("helloworld.Greeter")
interface Greeter {
  sayHello(req: HelloRequest): Promise<HelloReply | GrpcError>;
  lotsOfReplies(req: HelloRequest): AsyncGenerator<HelloReply | GrpcError>;
}

class MyGreeter {
  async sayHello(req: HelloRequest): Promise<HelloReply | GrpcError> {
    let r = new HelloReply();
    r.message = "hello " + req.name;
    return r;
  }

  async *lotsOfReplies(
    req: HelloRequest,
  ): AsyncGenerator<HelloReply | GrpcError> {
    let r = new HelloReply();
    r.message = "hi " + req.name;
    yield r;
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer({ reflection: true });
  server.add(greeterService(new MyGreeter()));
  // Register an additional raw FileDescriptorProto.
  const customBytes = encodeFileDescriptorProto({
    name: "custom/extra.proto",
    packageName: "custom",
    syntax: "proto3",
    messages: [
      {
        name: "ExtraMsg",
        fields: [
          {
            name: "id",
            number: 1,
            type: ProtoFieldType.INT64,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
        ],
      },
    ],
  });
  server.registerFileDescriptorProto(customBytes);

  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const refl = new ServerReflectionClient(url);
  const svcs = await refl.listServices();
  console.log(
    "has services:",
    svcs.includes("helloworld.Greeter"),
    svcs.includes("grpc.health.v1.Health"),
    svcs.includes("grpc.reflection.v1.ServerReflection"),
    svcs.includes("grpc.reflection.v1alpha.ServerReflection"),
  );

  // file_by_filename for @service generated descriptor.
  const greeterFiles = await refl.fileByFilename("helloworld/greeter.proto");
  const fd = decodeFileDescriptorProto(greeterFiles[0]);
  const svc0 = fd.services![0].clone();
  console.log(
    "file_by_filename:",
    fd.name,
    fd.packageName,
    svc0.name,
    svc0.methods[0].name,
    svc0.methods[1].name,
    svc0.methods[1].serverStreaming === true,
  );
  let msgNames: string[] = [];
  for (const m of fd.messages!) msgNames.push(m.name);
  console.log("messages:", msgNames[0], msgNames[1], msgNames[2]);

  // file_containing_symbol for service, method, message, and nested dependency with leading dot.
  const symSvc = decodeFileDescriptorProto(
    (await refl.fileContainingSymbol("helloworld.Greeter"))[0],
  );
  console.log("symbol service:", symSvc.name);

  const symMethod = decodeFileDescriptorProto(
    (await refl.fileContainingSymbol("helloworld.Greeter.SayHello"))[0],
  );
  console.log("symbol method:", symMethod.name);

  const symMsg = decodeFileDescriptorProto(
    (await refl.fileContainingSymbol("helloworld.HelloRequest"))[0],
  );
  console.log("symbol message:", symMsg.name);

  const symMeta = decodeFileDescriptorProto(
    (await refl.fileContainingSymbol(".helloworld.Meta"))[0],
  );
  console.log("symbol nested leading dot:", symMeta.name);

  // Manually registered FileDescriptorProto lookup.
  const customFd = decodeFileDescriptorProto(
    (await refl.fileContainingSymbol("custom.ExtraMsg"))[0],
  );
  console.log("custom file:", customFd.name, customFd.messages![0].name);

  // Built-in Health service descriptor lookup.
  const healthFd = decodeFileDescriptorProto(
    (await refl.fileByFilename("grpc/health/v1/health.proto"))[0],
  );
  console.log("health file:", healthFd.name);

  // Unknown symbol and unknown filename return NOT_FOUND (5).
  let unknownSymCode: i64 = 0;
  try {
    await refl.fileContainingSymbol("no.such.Symbol");
  } catch (e) {
    if (e instanceof GrpcError) unknownSymCode = e.code;
  }
  console.log("unknown symbol:", unknownSymCode);

  let unknownFileCode: i64 = 0;
  try {
    await refl.fileByFilename("missing.proto");
  } catch (e) {
    if (e instanceof GrpcError) unknownFileCode = e.code;
  }
  console.log("unknown file:", unknownFileCode);

  // v1alpha alias works identically.
  const reflAlpha = new ServerReflectionClient(url, { v1alpha: true });
  const alphaSvcs = await reflAlpha.listServices();
  const alphaFd = decodeFileDescriptorProto(
    (await reflAlpha.fileContainingSymbol("helloworld.Greeter"))[0],
  );
  console.log(
    "v1alpha ok:",
    alphaSvcs.includes("helloworld.Greeter"),
    alphaFd.name,
  );

  stop.abort();
  await srv;
}
