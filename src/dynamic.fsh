import { cloneExpr } from "./rebuild.fsh";
import { thunkTailCalls } from "./tails.fsh";
import { assignedNames } from "./flow.fsh";
import { walk } from "./nodes.fsh";
import { type InstanceId, type DynTable } from "./arenas.fsh";
import { rustClassOf } from "./rust.fsh";
import { Lowering } from "./arithmetic.fsh";
import type { Expr, Param, Span } from "./parser.fsh";
import { DYN, Conversions } from "./layout.fsh";
import { made } from "./match.fsh";
import {
  SLEEP,
  YIELD_NOW,
  copyField,
  copyMethod,
  type FutureType,
  type GeneratorType,
  type InteriorType,
  type SharedType,
  type BlockType,
  type ClosureType,
  type DynType,
  type Method,
  type Field,
  type ClassType,
  type ObjectType,
  type UnionType,
  type Type,
} from "./typing.fsh";
import { isDyn, ONABORT, TCP_OPTIONS, UDP_OPTIONS } from "./context.fsh";
import {
  type CodegenHost,
  DISPOSING,
  Hooks,
  declared,
  exprKey,
  isPlace,
  quoted,
  typeOwner,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";

// Values reached through a table: `Dyn` boxes and their vtables, thunks, generators' and
// tasks' slots, shared and cell values, and UDP sockets.
export class Dynamic<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
  }

  futures(this: Mut<this>): Futures<H> {
    return new Futures(this.host);
  }

  // A Semaphore's or Channel's method, or a JsValue's. Those that wait give a future holding a
  // count on the block, and for `send` the value going in.
  blockCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const t = this.host.referent(
      this.host.valueType(callee.object),
    ) as BlockType;
    const handle = this.host.temp();
    const line = `${handle} = load ptr, ptr ${this.host.receiver(callee.object, false)}`;
    this.host.emit(line);
    if (this.host.tables.jsMethods.has(e)) {
      const get2 = this.host.typeAt(e);
      return this.host.jsMethod(
        handle,
        callee.name,
        e.args,
        get2,
        `'${callee.name}' of '${this.host.tables.typing.show(t)}' gave`,
        e,
      );
    }
    if (
      this.host.tables.jsAccessors.has(e) &&
      (callee.name === "call" || callee.name === "invoke")
    )
      return this.host.jsInvoke(e, handle, callee.name === "invoke");
    if (this.host.tables.jsAccessors.has(e)) {
      const [made, has] = [this.host.temp(), this.host.temp()];
      const at =
        callee.name === "at"
          ? `i64 ${this.host.value(e.args[0]!, false)}`
          : `ptr ${this.host.value(e.args[0]!, false)}`;
      const line2 = `call ${callee.name === "has" ? "i32" : "ptr"} @fsh_rt_js_${callee.name}(ptr ${handle}, ${at}, ptr ${this.host.panicAt({ start: e.start, end: e.end })})`;
      this.transfers().unwinding(line2, made);
      if (callee.name !== "has") return made;
      this.host.emit(`${has} = icmp ne i32 ${made}, 0`);
      return has;
    }
    // `localAddr()` and `peerAddr()`: the runtime's host and port as `{ host, port }`, fields in
    // name order, or the IoError its parts make.
    if (callee.name === "localAddr" || callee.name === "peerAddr") {
      const [hostAt, portAt, parts, status] = [
        this.host.alloca("ptr"),
        this.host.alloca("i64"),
        this.host.alloca("[4 x ptr]"),
        this.host.temp(),
      ];
      this.host.emit(
        `${status} = call i32 @fsh_rt_socket_addr(ptr ${handle}, i32 ${callee.name === "peerAddr" ? 1 : 0}, ptr ${hostAt}, ptr ${portAt}, ptr ${parts})`,
      );
      const [failed, bad, good] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${failed} = icmp ne i32 ${status}, 1`);
      this.host.emit(`br i1 ${failed}, label %${bad}, label %${good}`);
      this.host.startBlock(bad);
      const io = this.host.cur().raises.get(e)!.from as ClassType;
      const thrown = this.host.ioError(parts, io);
      this.host.raised(e, thrown);
      this.host.startBlock(good);
      const address = this.host.tables.typing.address();
      const [host, port, withHost, withPort] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${host} = load ptr, ptr ${hostAt}`);
      this.host.emit(`${port} = load i64, ptr ${portAt}`);
      this.host.emit(
        `${withHost} = insertvalue ${this.host.llvm(address)} undef, ptr ${host}, ${this.host.tables.typing.fieldPath(address, "host").join(", ")}`,
      );
      this.host.emit(
        `${withPort} = insertvalue ${this.host.llvm(address)} ${withHost}, i64 ${port}, ${this.host.tables.typing.fieldPath(address, "port").join(", ")}`,
      );
      if (!this.host.typed(e))
        this.host.pending.push({ v: withPort, type: address });
      return withPort;
    }
    // `stream.shutdown(how)`, "write" when not given; a string naming no half panics.
    if (callee.name === "shutdown") {
      const how =
        e.args.length > 0
          ? this.host.value(e.args[0]!, false)
          : this.host.text("write");
      const [known, bad] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${known} = call i32 @fsh_rt_socket_shutdown(ptr ${handle}, ptr ${how})`,
      );
      this.host.emit(`${bad} = icmp eq i32 ${known}, 0`);
      new Lowering(this.host).panicIf(
        bad,
        "a stream's 'shutdown' takes 'read', 'write' or 'both'",
        { start: e.start, end: e.end },
      );
      return undefined;
    }
    // `group.spawn(p)`: the future's frame moves into a new task of the group, with the glue
    // that gives the group the error it throws.
    if (
      callee.name === "spawn" &&
      this.host.tables.typing.rec(t).which === "TaskGroup"
    ) {
      const future = this.host.valueType(e.args[0]!) as FutureType;
      const [poll, drop, dropOutput] = this.host.taskGlue(future, true);
      const frame = this.host.alloca(this.host.llvm(future));
      const line6 = `store ${this.host.llvm(future)} ${this.transfers().owned(e.args[0]!)}, ptr ${frame}`;
      this.host.emit(line6);
      const raised = this.host.cur().raises.get(e);
      const fail =
        raised !== undefined
          ? this.futures().groupFail(future, raised.from, raised.to, {
              start: e.start,
              end: e.end,
            })
          : "null";
      const [taskName, taskSite] = [
        this.host.taskName(future),
        this.host.taskSite({ start: e.start, end: e.end }),
      ];
      this.transfers().unwinding(
        `call void @fsh_rt_group_spawn(ptr ${handle}, ptr ${poll}, ptr ${drop}, ptr ${dropOutput}, ptr ${fail}, ptr ${frame}, i64 ${this.host.sizeOf(this.host.llvm(future))}, i64 ${this.host.sizeOf(this.host.pollType(future))}, ptr ${taskName}, ptr ${taskSite})`,
      );
      return undefined;
    }
    if (callee.name === "abort") {
      const reason =
        e.args.length > 0 ? this.host.value(e.args[0]!, false) : "null";
      this.host.emit(
        `call void @fsh_rt_signal_abort_with(ptr ${handle}, ptr ${reason})`,
      );
      return undefined;
    }
    if (callee.name === "addEventListener" || callee.name === ONABORT) {
      const listener = this.transfers().owned(e.args[e.args.length - 1]!);
      const [data, table] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${data} = extractvalue ${DYN} ${listener}, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} ${listener}, 1`);
      this.host.emit(
        `call void @fsh_rt_abort_listen(ptr ${handle}, ptr ${data}, ptr ${table}, i32 ${callee.name === ONABORT ? 1 : 0})`,
      );
      return undefined;
    }
    if (callee.name === "throwIfAborted") {
      const [aborted, yes, stop, fine] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(
        `${aborted} = call i32 @fsh_rt_signal_aborted(ptr ${handle})`,
      );
      this.host.emit(`${yes} = icmp ne i32 ${aborted}, 0`);
      this.host.emit(`br i1 ${yes}, label %${stop}, label %${fine}`);
      this.host.startBlock(stop);
      const part = this.host.cur().raises.get(e)!.from;
      // Its message is the signal's reason.
      const why = this.host.temp();
      this.host.emit(`${why} = call ptr @fsh_rt_signal_reason(ptr ${handle})`);
      const abortError2 = this.host.errorStruct(
        part as ClassType,
        "AbortError",
        why,
      );
      this.host.raised(e, abortError2);
      this.host.startBlock(fine);
      return undefined;
    }
    // A settle the cell no longer takes leaves its value here to drop.
    if (callee.name === "settle") {
      const of = this.host.tables.typing.lower(
        this.host.tables.typing.rec(t).of,
      );
      const [slot, taken, kept, drop, done] = [
        this.host.alloca(this.host.llvm(of)),
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      const line3 = `store ${this.host.llvm(of)} ${this.transfers().owned(e.args[0]!)}, ptr ${slot}`;
      this.host.emit(line3);
      this.host.emit(
        `${taken} = call i32 @fsh_rt_channel_settle(ptr ${handle}, ptr ${slot})`,
      );
      const no = this.host.temp();
      this.host.emit(`${no} = icmp eq i32 ${taken}, 0`);
      this.host.emit(`br i1 ${no}, label %${drop}, label %${done}`);
      this.host.startBlock(drop);
      this.host.emit(`${kept} = load ${this.host.llvm(of)}, ptr ${slot}`);
      this.host.dispose(kept, of);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      return undefined;
    }
    if (callee.name === "isQuiet") {
      const made = this.host.temp();
      this.host.emit(`${made} = call i1 @fsh_rt_tcp_quiet(ptr ${handle})`);
      return made;
    }
    if (
      callee.name === "startTls" ||
      callee.name === "listenTls" ||
      callee.name === "reloadTls" ||
      callee.name === "protocol" ||
      callee.name === "tlsSession"
    ) {
      const made = this.host.temp();
      const named =
        callee.name === "startTls"
          ? "client"
          : callee.name === "listenTls"
            ? "listen"
            : callee.name === "reloadTls"
              ? "reload"
              : callee.name === "tlsSession"
                ? "session"
                : "protocol";
      const args = e.args
        .map((a) => `, ptr ${this.host.value(a, false)}`)
        .join("");
      const line4 = `${made} = call ptr @fsh_rt_tls_${named}(ptr ${handle}${args})`;
      this.host.emit(line4);
      if (!this.host.typed(e))
        this.host.pending.push({ v: made, type: "string" });
      return made;
    }
    if (
      callee.name === "tryAcquire" ||
      callee.name === "trySend" ||
      callee.name === "tryReceive"
    )
      return this.blockTry(e, callee, t, handle);
    if (callee.name === "available" || callee.name === "close") {
      const result = this.host.temp();
      if (callee.name === "close") {
        this.host.emit(`call void @fsh_rt_channel_close(ptr ${handle})`);
        return undefined;
      }
      this.host.emit(
        `${result} = call i64 @fsh_rt_semaphore_available(ptr ${handle})`,
      );
      return result;
    }
    if (
      this.host.tables.typing.rec(t).which === "UdpSocket" &&
      UDP_OPTIONS.includes(callee.name)
    )
      return this.udpOption(e, callee, handle);
    if (
      this.host.tables.typing.rec(t).which === "TcpStream" &&
      TCP_OPTIONS.includes(callee.name)
    )
      return this.tcpOption(e, callee, handle);
    if (callee.name === "addPermits") {
      const slots = this.host.value(e.args[0]!, false);
      this.slotsChecked(slots, e);
      this.host.emit(
        `call void @fsh_rt_semaphore_add(ptr ${handle}, i64 ${slots})`,
      );
      return undefined;
    }
    const future = this.host.typeAt(e) as FutureType;
    if (this.host.tables.typing.rec(t).which === "UdpSocket")
      return this.udpFrame(e, handle, future);
    // What an acquire, send, read or write carries: the slots, the value going in, the most
    // bytes, or the bytes.
    const carried = [
      "acquire",
      "acquireMany",
      "send",
      "read",
      "write",
    ].includes(callee.name)
      ? this.host.tables.typing.rec(future).frame[2]!.type
      : undefined;
    const given =
      callee.name === "acquire"
        ? "1"
        : carried === undefined
          ? undefined
          : carried === "i64"
            ? this.host.value(e.args[0]!, false)
            : this.transfers().owned(e.args[0]!);
    if (callee.name === "acquireMany") this.slotsChecked(given!, e);
    let frame = this.host.temp();
    const line5 = `${frame} = insertvalue ${this.host.llvm(future)} zeroinitializer, ptr ${this.host.copied(handle, t)}, 1`;
    this.host.emit(line5);
    if (given !== undefined) {
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${this.host.llvm(future)} ${frame}, ${this.host.llvm(carried!)} ${given}, 2`,
      );
      frame = next;
    }
    return this.host.signalled(e, future, frame);
  }

  // A try that never waits: 'tryAcquire' a Permit or null, 'tryReceive' the oldest value or null,
  // and 'trySend' null once the value is in, or the value back from its slot.
  blockTry(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: BlockType,
    handle: string,
  ): string {
    const option = this.host.typeAt(e)!;
    const none = this.host.convert("zeroinitializer", "null", option);
    const [got, result] = [this.host.temp(), this.host.temp()];
    if (callee.name === "tryAcquire") {
      const permit = this.host.temp();
      this.host.emit(
        `${permit} = call ptr @fsh_rt_semaphore_try_acquire(ptr ${handle})`,
      );
      this.host.emit(`${got} = icmp ne ptr ${permit}, null`);
      const permitType = this.host.tables.typing.blockType("Permit");
      const some = this.host.convert(permit, permitType, option);
      this.host.emit(
        `${result} = select i1 ${got}, ${this.host.llvm(option)} ${some}, ${this.host.llvm(option)} ${none}`,
      );
      return result;
    }
    const of = this.host.tables.typing.lower(this.host.tables.typing.rec(t).of);
    const [slot, outcome, read] = [
      this.host.alloca(this.host.llvm(of)),
      this.host.temp(),
      this.host.temp(),
    ];
    if (callee.name === "trySend") {
      const line = `store ${this.host.llvm(of)} ${this.transfers().owned(e.args[0]!)}, ptr ${slot}`;
      this.host.emit(line);
    }
    this.host.emit(
      `${outcome} = call i32 @fsh_rt_channel_${callee.name === "trySend" ? "try_send" : "try_receive"}(ptr ${handle}, ptr ${slot})`,
    );
    this.host.emit(`${got} = icmp ne i32 ${outcome}, 0`);
    this.host.emit(`${read} = load ${this.host.llvm(of)}, ptr ${slot}`);
    return new Conversions(this.host).optionWhere(
      got,
      read,
      of,
      option,
      callee.name === "trySend",
    );
  }

  // A semaphore's slots, which can't be negative.
  slotsChecked(
    this: Mut<this>,
    slots: string,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): void {
    const negative = this.host.temp();
    this.host.emit(`${negative} = icmp slt i64 ${slots}, 0`);
    new Lowering(this.host).panicIf(
      negative,
      "a semaphore's number of slots can't be negative",
      { start: e.start, end: e.end },
    );
  }

  // A UdpSocket's option, set at once: a flag or the TTL as an i64, or a group and an interface,
  // empty for the system's choice. A failure raises the IoError the runtime gave the parts of.
  udpOption(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    handle: string,
  ): string | undefined {
    const which = UDP_OPTIONS.indexOf(callee.name);
    const group =
      callee.name === "joinMulticast" || callee.name === "leaveMulticast";
    let value = "0";
    if (!group) {
      value = this.host.value(e.args[0]!, false);
      if (callee.name !== "setMulticastTtl") {
        const wide = this.host.temp();
        this.host.emit(`${wide} = zext i1 ${value} to i64`);
        value = wide;
      }
    }
    const address = group ? this.host.value(e.args[0]!, false) : "null";
    const iface = !group
      ? "null"
      : e.args.length > 1
        ? this.host.value(e.args[1]!, false)
        : this.host.text("");
    const [parts, status, failed, bad, good] = [
      this.host.alloca("[4 x ptr]"),
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`store [4 x ptr] zeroinitializer, ptr ${parts}`);
    this.host.emit(
      `${status} = call i32 @fsh_rt_udp_option(ptr ${handle}, i32 ${which}, i64 ${value}, ptr ${address}, ptr ${iface}, ptr ${parts})`,
    );
    this.host.emit(`${failed} = icmp ne i32 ${status}, 1`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${good}`);
    this.host.startBlock(bad);
    const part = this.host.cur().raises.get(e)!.from as ClassType;
    const ioError2 = this.host.ioError(parts, part);
    this.host.raised(e, ioError2);
    this.host.startBlock(good);
    return undefined;
  }

  // A TcpStream's option, set at once: a flag widened to an i64, or milliseconds, then a
  // keepalive's initial delay. Left out, a flag is true for 'setNoDelay' and false for
  // 'setKeepAlive', and the delay 0. A failure raises the IoError the runtime gave the parts of.
  tcpOption(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    handle: string,
  ): string | undefined {
    const which = TCP_OPTIONS.indexOf(callee.name);
    let value = which === 0 ? "1" : "0";
    if (e.args.length > 0) {
      value = this.host.value(e.args[0]!, false);
      if (which < 2) {
        const wide = this.host.temp();
        this.host.emit(`${wide} = zext i1 ${value} to i64`);
        value = wide;
      }
    }
    const extra = e.args.length > 1 ? this.host.value(e.args[1]!, false) : "0";
    const [parts, status, failed, bad, good] = [
      this.host.alloca("[4 x ptr]"),
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`store [4 x ptr] zeroinitializer, ptr ${parts}`);
    this.host.emit(
      `${status} = call i32 @fsh_rt_tcp_option(ptr ${handle}, i32 ${which}, i64 ${value}, i64 ${extra}, ptr ${parts})`,
    );
    this.host.emit(`${failed} = icmp ne i32 ${status}, 1`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${good}`);
    this.host.startBlock(bad);
    const part = this.host.cur().raises.get(e)!.from as ClassType;
    const thrown = this.host.ioError(parts, part);
    this.host.raised(e, thrown);
    this.host.startBlock(good);
    return undefined;
  }

  // A UdpSocket's wait: a count on the socket, then what its leaf's frame carries in order, the
  // bytes and address of a send, a connect's address, or nothing for a receive.
  udpFrame(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    handle: string,
    future: FutureType,
  ): string {
    let frame = this.host.temp();
    const blockType2 = this.host.tables.typing.blockType("UdpSocket");
    const line = `${frame} = insertvalue ${this.host.llvm(future)} zeroinitializer, ptr ${this.host.copied(handle, blockType2)}, 1`;
    this.host.emit(line);
    const name = (e.callee as Extract<Expr, { kind: "member" }>).name;
    const args = e.args.slice(
      0,
      name === "sendTo" ? 3 : name === "connect" ? 2 : name === "send" ? 1 : 0,
    );
    let iAt: usize = 0;
    for (const arg of args) {
      const i = iAt;
      iAt++;
      const type =
        this.host.tables.typing.rec(future).frame[(2 + i) as usize]!.type;
      const [v, next] = [
        type === "i64"
          ? this.host.value(arg, false)
          : this.transfers().owned(arg),
        this.host.temp(),
      ];
      this.host.emit(
        `${next} = insertvalue ${this.host.llvm(future)} ${frame}, ${this.host.llvm(type)} ${v}, ${2 + i}`,
      );
      frame = next;
    }
    return this.host.signalled(e, future, frame);
  }

  // A new block for a Dyn's value. At least a byte, so an empty class has an address of its own.
  // A shared Dyn's block is counted: the runtime keeps its count in 16 bytes before the value.
  dynBlock(this: Mut<this>, type: Type, counted = false): string {
    const [end, size, empty, some, block] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${end} = getelementptr ${this.host.llvm(type)}, ptr null, i64 1`,
    );
    this.host.emit(`${size} = ptrtoint ptr ${end} to i64`);
    this.host.emit(`${empty} = icmp eq i64 ${size}, 0`);
    this.host.emit(`${some} = select i1 ${empty}, i64 1, i64 ${size}`);
    this.host.emit(
      `${block} = call ptr @${counted ? "fsh_rt_dyn_alloc" : "fsh_rt_alloc"}(i64 ${some})`,
    );
    return block;
  }

  // A value moved into a new Dyn's block, with the vtable of its type for the Dyn's interface.
  box(this: Mut<this>, v: string, type: Type, to: DynType): string {
    const [made, dyn] = [this.host.temp(), this.host.temp()];
    const block = this.dynBlock(type, this.sharesDyn(to));
    this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${block}`);
    this.host.emit(`${made} = insertvalue ${DYN} undef, ptr ${block}, 0`);
    const table = this.vtable(type, to);
    this.host.emit(`${dyn} = insertvalue ${DYN} ${made}, ptr ${table}, 1`);
    this.host.boxed = { dyn, vtable: table };
    return dyn;
  }

  // A Dyn whose interface lets a field be written isn't shared, so a write through one Dyn never
  // shows through its clone or copy.
  sharesDyn(to: DynType): boolean {
    return (
      this.host.tables.typing.sharesDyn(to) &&
      this.host.tables.typing
        .rec(this.host.tables.typing.rec(to).of)
        .fields.every((f) => f.readonly === true)
    );
  }

  // The vtable of a type for an interface: drop the block, copy it (the compiler's copies),
  // clone it as '.clone()' would (null when the type can't be), then a slot per member. A
  // shared Dyn's copy and clone count the block again and its drop gives a count up. Any other
  // Dyn's copy is its clone, so state it holds in an Atomic or a Lock is never split in two.
  vtable(this: Mut<this>, type: Type, to: DynType): string {
    const key = `${this.host.tables.typing.keyId(type)} ${this.host.tables.typing.keyId(to)}`;
    const made = this.host.vtables.get(key);
    if (made !== undefined && made !== "") return made;
    const line = `${this.host.tables.typing.described(type)} as ${this.host.tables.typing.described(to)}`;
    const n = this.host.stableId("vtable", line, key);
    const name = `@fsh.vtable.${n}`;
    this.host.vtables.set(key, name);
    const table = this.host.tables.dynMembers.get(key)!;
    let slots: string[];
    if (this.sharesDyn(to)) {
      // A shared Dyn's '.clone()' runs its class's own clone when it has one, and otherwise shares.
      const own = table.clone !== undefined && table.clone !== "copy";
      slots = [
        this.dynRelease(type, n),
        "@fsh_rt_dyn_retain",
        own === true
          ? this.dynClone(type, n, table, true)
          : "@fsh_rt_dyn_retain",
      ];
    } else {
      // A Rust value is never copied, nor an instance with a disposer, so a Dyn holding one, as a
      // boxed future whose frame does, panics if it ever is.
      let rust: string | undefined = undefined;
      this.host.tables.typing.holdsPart(type, (u) => {
        if (rust === undefined)
          rust = rustClassOf(this.host.tables.typing, u)?.name;
        return rust !== undefined;
      });
      // A value holding nothing pinned copies as the compiler copies, its own Dyns through their
      // own vtables; one that does would split that state, so its copy panics.
      const pinned = this.host.tables.typing.holdsPart(type, (u) => {
        if (typeof u === "string") return false;
        const r = this.host.tables.typing.rec(u);
        return (
          (r.kind === "interior" && r.which !== "Cell") ||
          (r.kind === "block" &&
            (r.which === "Semaphore" || r.which === "Permit")) ||
          r.kind === "handle" ||
          r.kind === "generator" ||
          r.kind === "future"
        );
      });
      const copies = !pinned;
      // The compiler's copy is made only for a slot that holds it, so no helper goes unused.
      const copied =
        copies || table.clone === "copy"
          ? rust !== undefined
            ? this.dynUncopyable(rust!)
            : this.host.moveOnly(type)
              ? this.dynUncopyable()
              : this.dynCopy(type, n)
          : "";
      const cloned =
        table.clone === "copy" ? copied : this.dynClone(type, n, table);
      const copy = copies
        ? copied
        : table.clone !== undefined
          ? cloned
          : this.dynUncopyable();
      slots = [this.dynDrop(type, n), copy, cloned];
    }
    const more = this.dynSlots(type, n, to, table);
    for (const pushed of more) slots.push(pushed);
    // After an async generator's `next()`, what has it end instead, or null when it has no `finally`
    // to run.
    const of = this.host.tables.typing.rec(to).of;
    const held = this.host.recOf(type);
    if (this.host.tables.typing.generatorElement(of, true) !== undefined)
      slots.push(
        held?.kind === "generator" && held.finalizes === true
          ? this.generatorEnd(n)
          : "null",
      );
    // An error-like value boxed as a cause keeps how it prints, so an Error prints its cause
    // chain as Node does.
    if (
      this.host.tables.typing.rec(this.host.tables.typing.rec(to).of).name ===
      "ErrorLike"
    )
      slots.push(this.inspectThunk(type, n));
    // A stored callable's prints the function it holds and reports its identity, so every
    // callable's vtable has both slots and callables of one signature keep one shape.
    if (
      this.host.tables.typing.callableOf.has(this.host.tables.typing.rec(to).of)
    ) {
      slots.push(this.functionThunk(type, n));
      slots.push(this.fnIdThunk(type, n));
    }
    this.host.globals.push(
      `${name} = internal constant [${slots.length} x ptr] [${slots.map((s) => `ptr ${s}`).join(", ")}]`,
    );
    this.host.vtableSlots.set(name, slots);
    return name;
  }

  // An empty value for each optional parameter a closure has past the `passed` its callable gives.
  leftOut(this: Mut<this>, target: InstanceId, passed: usize): string[] {
    let out: string[] = [];
    if (this.host.bodyAt(target).closure === undefined) return out;
    for (const p of this.host.bodyAt(target).params.slice(passed as i64)) {
      const local = this.host.inst(target).locals.get(p)!;
      const type = this.host.loc(local).type;
      const empty = this.host.convert("zeroinitializer", "null", type);
      out.push(`${this.host.llvm(type)} ${empty}`);
    }
    return out;
  }

  // Emits a thunk taking the pointer to a Dyn's block, then `params`, its body from `fill`. It
  // is a function of its own, so nothing the function being emitted holds drops in it.
  thunk(
    this: Mut<this>,
    name: string,
    returns: string,
    fill: (cg: Mut<H>) => void,
    params: string[] = [],
  ) {
    const saved = this.host.setAside();
    fill(this.host);
    const takes = ["ptr %p", ...params];
    this.host.out.push(
      `define internal ${returns} ${name}(${takes.join(", ")}) unnamed_addr ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    const bodyLines =
      this.host.allocas.length === 0
        ? thunkTailCalls(this.host.body.slice(), takes, returns)
        : this.host.body.slice();
    for (const pushed of bodyLines) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
  }

  // A boxed value's inspect tree at a depth, as console.log would make it for its own type.
  inspectThunk(this: Mut<this>, type: Type, n: string): string {
    const name = `@fsh.dyn.inspect.${n}`;
    this.thunk(
      name,
      "ptr",
      (cg) => {
        const v = cg.temp();
        cg.emit(`${v} = load ${cg.llvm(type)}, ptr %p`);
        const line = `ret ptr ${cg.inspectTree(v, type, "%d")}`;
        cg.emit(line);
      },
      ["i64 %d"],
    );
    return name;
  }

  // A boxed callable's inspect tree: a closure's or another callable's as they print, any other
  // value's as an anonymous function.
  functionThunk(this: Mut<this>, type: Type, n: string): string {
    const kind = this.host.kindOf(type);
    if (kind === "closure" || kind === "dyn") return this.inspectThunk(type, n);
    const name = `@fsh.dyn.inspect.${n}`;
    this.thunk(
      name,
      "ptr",
      (cg) => {
        const node = cg.temp();
        const line = `${node} = call ptr @fsh_rt_insp_text(ptr ${cg.cString("[Function (anonymous)]")})`;
        cg.emit(line);
        cg.emit(`ret ptr ${node}`);
      },
      ["i64 %d"],
    );
    return name;
  }

  // A boxed callable's identity: the trailing i64 of a closure struct, forwarded through an inner
  // callable Dyn, or the block address for any other boxed callable value.
  fnIdThunk(this: Mut<this>, type: Type, n: string): string {
    const name = `@fsh.dyn.fnid.${n}`;
    const kind = this.host.kindOf(type);
    this.thunk(name, "i64", (cg) => {
      if (kind === "closure") {
        const r = cg.tables.typing.rec(type as ClosureType);
        const [at, id] = [cg.temp(), cg.temp()];
        cg.emit(
          `${at} = getelementptr ${cg.llvm(type)}, ptr %p, i32 0, i32 ${r.fields.length}`,
        );
        cg.emit(`${id} = load i64, ptr ${at}`);
        cg.emit(`ret i64 ${id}`);
        return;
      }
      if (
        kind === "dyn" &&
        cg.tables.typing.callableOf.has(
          cg.tables.typing.rec(type as DynType).of,
        )
      ) {
        const [dyn, data, table, id] = [
          cg.temp(),
          cg.temp(),
          cg.temp(),
          cg.temp(),
        ];
        cg.emit(`${dyn} = load ${DYN}, ptr %p`);
        cg.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
        cg.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
        const fn = new Dynamic(cg).vslot(table, 2);
        cg.emit(`${id} = call i64 ${fn}(ptr ${data})`);
        cg.emit(`ret i64 ${id}`);
        return;
      }
      const id = cg.temp();
      cg.emit(`${id} = ptrtoint ptr %p to i64`);
      cg.emit(`ret i64 ${id}`);
    });
    return name;
  }

  // A shared Dyn's drop: the last count drops the value and frees its block.
  dynRelease(this: Mut<this>, type: Type, n: string): string {
    const name = `@fsh.dyn.release.${n}`;
    this.thunk(name, "void", (cg) => {
      const [last, gone, kept, v] = [
        cg.temp(),
        cg.label(),
        cg.label(),
        cg.temp(),
      ];
      cg.emit(`${last} = call i1 @fsh_rt_dyn_release(ptr %p)`);
      cg.emit(`br i1 ${last}, label %${gone}, label %${kept}`);
      cg.startBlock(gone);
      cg.droppedAt("%p", v, type);
      cg.emit("call void @fsh_rt_dyn_free(ptr %p)");
      cg.emit(`br label %${kept}`);
      cg.startBlock(kept);
      cg.emit("ret void");
    });
    return name;
  }

  // The copy of a Dyn whose value can't be cloned: it panics rather than split state in two,
  // naming the Rust type when a Rust value is what can't be copied.
  dynUncopyable(this: Mut<this>, rust = ""): string {
    const name =
      rust !== ""
        ? `@"fsh.dyn.uncopyable.${quoted(rust)}"`
        : `@"fsh.dyn.uncopyable"`;
    if (!this.host.uncopyable.has(rust)) {
      this.host.uncopyable.add(rust);
      const why =
        rust !== ""
          ? `its value holds a Rust '${rust}', which is moved, never copied; await the futures holding one, or move them rather than copy them`
          : "its value holds an Atomic, a Lock, a JoinHandle, a Rust value or something else changed or awaited in one place, so it can't be copied; keep it in a shared value, or give its interface no methods that change it";
      this.thunk(name, "ptr", (cg) => {
        const line = `call void @fsh_rt_panic(ptr ${cg.cString(`panicked while copying a Dyn:\n${why}\n`)})`;
        new Transfers(cg).unwinding(line);
        cg.emit("unreachable");
      });
    }
    return name;
  }

  dynDrop(this: Mut<this>, type: Type, n: string): string {
    const name = `@fsh.dyn.drop.${n}`;
    this.thunk(name, "void", (cg) => {
      const v = cg.temp();
      cg.droppedAt("%p", v, type);
      cg.emit("call void @fsh_rt_free(ptr %p)");
      cg.emit("ret void");
    });
    return name;
  }

  // A new block holding the compiler's copy of the value: what its copies and drops balance on.
  dynCopy(this: Mut<this>, type: Type, n: string): string {
    const name = `@fsh.dyn.copy.${n}`;
    this.thunk(name, "ptr", (cg) => {
      const t = cg.llvm(type);
      // Copied before its block is made, since a copy may panic part way.
      const slot = cg.alloca(t);
      const size = `i64 ${cg.sizeOf(t)}`;
      cg.intrinsics.add(
        "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
      );
      cg.emit(
        `call void @llvm.memcpy.p0.p0.i64(ptr ${slot}, ptr %p, ${size}, i1 false)`,
      );
      cg.copiedAt(slot, type);
      const block = new Dynamic(cg).dynBlock(type);
      cg.emit(
        `call void @llvm.memcpy.p0.p0.i64(ptr ${block}, ptr ${slot}, ${size}, i1 false)`,
      );
      cg.emit(`ret ptr ${block}`);
    });
    return name;
  }

  // What a Dyn's '.clone()' runs when the class has its own `clone`: a new block holding what
  // it gives. Null when the type can't be cloned, which the call panics on.
  dynClone(
    this: Mut<this>,
    type: Type,
    n: string,
    table: Ref<DynTable>,
    counted = false,
  ): string {
    if (table.clone === undefined || table.clone === "copy") return "null";
    const own = table.clone;
    const name = `@fsh.dyn.clone.${n}`;
    this.thunk(name, "ptr", (cg) => {
      const made = new Transfers(cg).invoke(own, "%p", [])!;
      const block = new Dynamic(cg).dynBlock(type, counted);
      cg.emit(`store ${cg.llvm(type)} ${made}, ptr ${block}`);
      cg.emit(`ret ptr ${block}`);
    });
    return name;
  }

  // A slot per interface member: each method, then each field. A method giving an interface
  // type can't be called through a Dyn, so its slot is null.
  dynSlots(
    this: Mut<this>,
    type: Type,
    n: string,
    to: DynType,
    { methods, fields, setters }: DynTable,
  ): string[] {
    // A boxed future's slots are its poll, which takes its frame as the block, and its cancel.
    if (
      this.host.tables.typing.promiseElement(
        this.host.tables.typing.rec(to).of,
      ) !== undefined
    ) {
      if (
        this.host.tables.typing.leafOf.get(type as FutureType)?.method ===
        "next"
      )
        return this.nextSlots(type as FutureType, n);
      const instance = this.host.futureOf.get(type as FutureType);
      if (instance !== undefined) this.host.cancelled.add(instance);
      const [polls, cancels] = this.polling(type as FutureType);
      const thrown = this.host.tables.typing.promiseThrows(to);
      const own = this.host.tables.typing.rec(type as FutureType).throws;
      const poll =
        thrown === undefined ||
        (own !== undefined &&
          this.host.tables.typing.lower(own) ===
            this.host.tables.typing.lower(thrown))
          ? polls
          : this.pollRelay(
              `@"fsh.dyn.${n}.poll"`,
              type as FutureType,
              to,
              polls,
            );
      return [poll, cancels];
    }
    if (isDyn(this.host.tables.typing, type))
      return [
        this.relayThunk(
          `@"fsh.dyn.${n}.call"`,
          type,
          this.host.tables.typing.rec(this.host.tables.typing.rec(to).of)
            .methods[0]!,
        ),
      ];
    const r = this.host.recOf(type);
    if (r?.kind === "generator")
      return [this.generatorNext(type as GeneratorType, n)];
    const abstract = (cg: Mut<H>, t: Type) =>
      cg.kindOf(t) === "interface" &&
      cg.tables.typing.promiseElement(t) === undefined;
    const declared = this.host.tables.typing
      .rec(this.host.tables.typing.rec(to).of)
      .methods.map((m) => copyMethod(m));
    let made: string[] = [];
    for (let i: usize = 0; i < declared.length; i++) {
      if (
        abstract(this.host, declared[i]!.returns) ||
        i >= methods.length ||
        methods[i] === undefined
      )
        made.push("null");
      else
        made.push(
          this.methodThunk(
            `@"fsh.dyn.${n}.${quoted(declared[i]!.name)}"`,
            type,
            declared[i]!,
            methods[i]!,
          ),
        );
    }
    const declaredFields = this.host.tables.typing
      .rec(this.host.tables.typing.rec(to).of)
      .fields.map((f) => copyField(f));
    for (let i: usize = 0; i < declaredFields.length; i++)
      made.push(
        this.fieldThunk(
          `@"fsh.dyn.${n}.get ${quoted(declaredFields[i]!.name)}"`,
          type,
          declaredFields[i]!,
          fields[i],
        ),
      );
    // Then a slot per field writing it, empty for a read-only one.
    for (let i: usize = 0; i < declaredFields.length; i++) {
      const f: Ref<Field> = declaredFields[i]!;
      const setter = setters !== undefined ? setters[i] : undefined;
      made.push(
        f.readonly === true
          ? "null"
          : this.fieldSetThunk(
              `@"fsh.dyn.${n}.set ${quoted(f.name)}"`,
              type,
              f,
              setter,
              fields[i],
            ),
      );
    }
    return made;
  }

  // A future's poll and cancel, each taking a pointer to it. An async function's are its own; one std's
  // `sleep` or `acquire` gives, or a boxed Promise, gets a pair made for it.
  polling(this: Mut<this>, future: FutureType | DynType): [string, string] {
    const instance = this.host.futureOf.get(future as FutureType);
    if (instance !== undefined)
      return [
        this.host.symbol(instance),
        this.futures().cancelSymbol(instance),
      ];
    const known = this.host.waitPolls.get(future);
    const line = this.host.tables.typing.described(future);
    const id = known ?? this.host.stableId("wait", line, typeOwner(future));
    const names: [string, string] = [
      `@"fsh.wait.${id}"`,
      `@"fsh.cancel.wait.${id}"`,
    ];
    if (known !== undefined) return names;
    this.host.waitPolls.set(future, id);
    const shape = this.futures().boxedShape(future);
    this.thunk(
      names[0],
      this.host.pollType(shape),
      (cg) => {
        const step = new Futures(cg).pollStep(future, "%p", {
          start: 0,
          end: 0,
        });
        const type = cg.pollType(shape);
        // Done, it is dropped where it is and left empty, as one awaited is.
        const finish = (cg: Mut<H>) => {
          if (cg.cleared("%p", future)) return;
          const old = cg.temp();
          cg.emit(`${old} = load ${cg.llvm(future)}, ptr %p`);
          cg.emit(`store ${cg.llvm(future)} zeroinitializer, ptr %p`);
          cg.dispose(old, future);
        };
        cg.startBlock(step.waiting);
        // `yieldNow` asks to be polled again at once, behind whatever else is waiting.
        if (future === YIELD_NOW) cg.emit("call void @fsh_rt_wake(ptr %cx)");
        const pending = new Futures(cg).polled(shape, 0);
        cg.emit(`ret ${type} ${pending}`);
        if (future !== YIELD_NOW && future !== SLEEP) {
          cg.startBlock(step.failed);
          if (cg.tables.typing.rec(shape).throws === undefined)
            cg.emit("unreachable");
          else {
            const error = step.error(cg);
            finish(cg);
            const failed = new Futures(cg).polled(shape, 2, undefined, error);
            cg.emit(`ret ${type} ${failed}`);
          }
        }
        cg.startBlock(step.ready);
        const v = step.value(cg);
        finish(cg);
        const done = new Futures(cg).polled(shape, 1, v);
        cg.emit(`ret ${type} ${done}`);
      },
      ["ptr %cx"],
    );
    this.thunk(
      names[1],
      "void",
      (cg) => {
        new Futures(cg).cancelAt("%p", future);
        cg.emit("ret void");
      },
      ["ptr %cx"],
    );
    return names;
  }

  // A boxed future's poll where its Promise throws more than the future does: the future's own
  // poll, its error, when it has one, converted to the Promise's.
  pollRelay(
    this: Mut<this>,
    name: string,
    future: FutureType,
    to: DynType,
    polls: string,
  ): string {
    const shape = this.futures().boxedShape(to);
    this.thunk(
      name,
      this.host.pollType(shape),
      (cg) => {
        const [raw, tag, made] = [cg.temp(), cg.temp(), cg.temp()];
        const call = `call ${cg.pollType(future)} ${polls}(ptr %p, ptr %cx)`;
        new Transfers(cg).unwinding(call, raw);
        cg.emit(`${tag} = extractvalue ${cg.pollType(future)} ${raw}, 0`);
        cg.emit(
          `${made} = insertvalue ${cg.pollType(shape)} zeroinitializer, i8 ${tag}, 0`,
        );
        let out = made;
        const gives = cg.tables.typing.rec(future).gives;
        if (gives !== "void") {
          const [v, next] = [cg.temp(), cg.temp()];
          cg.emit(`${v} = extractvalue ${cg.pollType(future)} ${raw}, 1`);
          cg.emit(
            `${next} = insertvalue ${cg.pollType(shape)} ${out}, ${cg.llvm(gives)} ${v}, 1`,
          );
          out = next;
        }
        const own = cg.tables.typing.rec(future).throws;
        if (own === undefined) {
          cg.emit(`ret ${cg.pollType(shape)} ${out}`);
          return;
        }
        const thrown = cg.tables.typing.rec(shape).throws!;
        const [failed, isFailed, ok] = [cg.temp(), cg.label(), cg.label()];
        cg.emit(`${failed} = icmp eq i8 ${tag}, 2`);
        cg.emit(`br i1 ${failed}, label %${isFailed}, label %${ok}`);
        cg.startBlock(ok);
        cg.emit(`ret ${cg.pollType(shape)} ${out}`);
        cg.startBlock(isFailed);
        const [error, next] = [cg.temp(), cg.temp()];
        cg.emit(`${error} = extractvalue ${cg.pollType(future)} ${raw}, 2`);
        const converted = new Transfers(cg).resultAs(error, own, thrown, {
          start: 0,
          end: 0,
        });
        const line = `${next} = insertvalue ${cg.pollType(shape)} ${out}, ${cg.llvm(thrown)} ${converted}, 2`;
        cg.emit(line);
        cg.emit(`ret ${cg.pollType(shape)} ${next}`);
      },
      ["ptr %cx"],
    );
    return name;
  }

  // A boxed async generator's `next()`: its future, borrowing the generator the block holds, boxed.
  generatorNext(this: Mut<this>, type: GeneratorType, n: string): string {
    const name = `@"fsh.dyn.${n}.next"`;
    this.thunk(name, DYN, (cg) => {
      const future = cg.tables.typing.leafFuture("next", type);
      const [frame, made] = [cg.temp(), cg.temp()];
      cg.emit(`${frame} = load ptr, ptr %p`);
      cg.emit(
        `${made} = insertvalue ${cg.llvm(future)} zeroinitializer, ptr ${frame}, 1`,
      );
      const nextResult2 = cg.tables.typing.nextResult(
        cg.tables.typing.rec(type).yields,
      );
      const lentPromise2 = cg.tables.typing.lentPromise(nextResult2);
      const line = `ret ${DYN} ${cg.box(made, future, lentPromise2)}`;
      cg.emit(line);
    });
    return name;
  }

  // Has the next resume of a boxed async generator end it.
  private generatorEnd(this: Mut<this>, n: string): string {
    const name = `@"fsh.dyn.${n}.end"`;
    this.thunk(name, "void", (cg) => {
      const frame = cg.temp();
      cg.emit(`${frame} = load ptr, ptr %p`);
      new Futures(cg).closing(frame);
      cg.emit("ret void");
    });
    return name;
  }

  // A boxed `next()` future's poll and cancel: the generator's own, through the pointer to it.
  nextSlots(this: Mut<this>, future: FutureType, n: string): string[] {
    const target = this.host.generatorOf.get(
      this.host.tables.typing.leafOf.get(future)!.of as GeneratorType,
    )!;
    this.host.cancelled.add(target);
    const generator = (cg: Mut<H>) => {
      const [slot, p] = [cg.temp(), cg.temp()];
      cg.emit(
        `${slot} = getelementptr ${cg.llvm(future)}, ptr %p, i32 0, i32 1`,
      );
      cg.emit(`${p} = load ptr, ptr ${slot}`);
      return p;
    };
    const poll = `@"fsh.dyn.${n}.poll"`;
    this.thunk(
      poll,
      this.host.pollType(future),
      (cg) => {
        const result = cg.temp();
        const line = `${result} = call ${cg.pollType(future)} ${cg.symbol(target)}(ptr ${generator(cg)}, ptr %cx)`;
        cg.emit(line);
        cg.emit(`ret ${cg.pollType(future)} ${result}`);
      },
      ["ptr %cx"],
    );
    const cancel = `@"fsh.dyn.${n}.cancel"`;
    this.thunk(
      cancel,
      "void",
      (cg) => {
        const line2 = `call void ${new Futures(cg).cancelSymbol(target)}(ptr ${generator(cg)}, ptr %cx)`;
        cg.emit(line2);
        cg.emit("ret void");
      },
      ["ptr %cx"],
    );
    return [poll, cancel];
  }

  // A method's slot: the type's method run on the block, its result as the interface gives it.
  // Through a method declaring `this: Own<this>` the Dyn is given up: its block is freed after,
  // and its value dropped first unless the type's method took it over.
  // A throwing callable's slot gives whether the call failed, then its value and its error, as
  // its function type has them; a closure throwing nothing never fails.
  // The block a switch's case is entered through, releasing first a subject the switch made.
  enterCase(
    this: Mut<this>,
    holding: boolean,
    entries: Mut<[string, string][]>,
    body: string,
  ): string {
    if (!holding) return body;
    const via = this.host.label();
    entries.push([via, body]);
    return via;
  }

  // A slot of a socket task's frame, and a name for what is read from it.
  taskField(
    this: Mut<this>,
    inner: Type,
    at: string,
    i: usize,
  ): [string, string] {
    const [ptr, v] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${ptr} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 ${i}`,
    );
    return [ptr, v];
  }

  // A closure stashed in `env` for a loop's calls, dropped once they are over or one panics.
  dropStashed(this: Mut<this>, env: string, closure: Type): void {
    if (!this.host.needsDrop(closure)) return;
    const kept = this.futures().unstash(env, closure);
    this.host.dispose(kept, closure);
  }

  // Given up, the block is freed once the method returns or unwinds: its value dropped first,
  // or for a base's owning method, the derived fields it doesn't know of.
  giveUp(
    this: Mut<this>,
    target: InstanceId,
    type: Type,
    upcasts: boolean,
    owner: ClassType | undefined,
  ): void {
    if (this.host.bodyAt(target).self?.owned !== true) {
      const old = this.host.temp();
      this.host.droppedAt("%p", old, type);
    } else if (upcasts) {
      for (
        let t = type as ClassType;
        t !== owner;
        t = this.host.tables.typing.rec(t).base!
      ) {
        const at = this.host.upcast("%p", type as ClassType, t);
        for (const [part, i] of this.host.parts(t)) {
          if (i === 0 || !this.host.needsDrop(part)) continue;
          const [slot, v] = [this.host.temp(), this.host.temp()];
          this.host.emit(
            `${slot} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 ${i}`,
          );
          this.host.droppedAt(slot, v, part);
        }
      }
    }
    this.host.emit("call void @fsh_rt_free(ptr %p)");
  }

  methodThunk(
    this: Mut<this>,
    name: string,
    type: Type,
    m: Ref<Method>,
    target: InstanceId,
  ): string {
    if (this.host.tables.typing.promiseElement(m.returns) !== undefined)
      return this.futureThunk(name, type, m, target);
    const returns =
      m.throws !== undefined
        ? this.host.throwing(m.returns, m.throws)
        : m.returns === "void"
          ? "void"
          : this.host.llvm(m.returns);
    this.thunk(
      name,
      returns,
      (cg) => {
        if (m.returns === "void" && new Dynamic(cg).givesFuture(target)) {
          const [made, future] = new Dynamic(cg).slotFuture(type, m, target);
          const [start, end] = [cg.bodyAt(target).start, cg.bodyAt(target).end];
          const site = cg.taskSite({ start, end });
          new Dynamic(cg).startTask(made, future, site);
          if (m.throws !== undefined) new Dynamic(cg).succeeded(m, undefined);
          else cg.emit("ret void");
          return;
        }
        const owner = cg.bodyAt(target).owner;
        const r = cg.recOf(type);
        const upcasts =
          r?.kind === "class" && owner !== undefined && owner !== type;
        const self = upcasts
          ? cg.upcast("%p", type as ClassType, owner!)
          : "%p";
        const owning = m.owned === true;
        // A closure may take fewer parameters than its callable passes: the rest are dropped here.
        const taken =
          cg.bodyAt(target).closure !== undefined
            ? cg.bodyAt(target).params.length
            : m.params.length;
        for (let i: usize = taken; i < m.params.length; i++)
          cg.dispose(`%a${i}`, m.params[i]!);
        const args = [
          ...m.params
            .slice(0, taken as i64)
            .map((p, i) => `${cg.llvm(p)} %a${i}`),
          ...new Dynamic(cg).leftOut(target, m.params.length),
        ];
        const give = (cg: Mut<H>, v: string | undefined) => {
          if (m.throws !== undefined) new Dynamic(cg).succeeded(m, v);
          else cg.emit(v === undefined ? "ret void" : `ret ${returns} ${v}`);
        };
        let result: string | undefined;
        if (m.throws !== undefined && cg.inst(target).throws !== undefined) {
          const shape = cg.resultType(target);
          const raw = cg.temp();
          const line = `call ${shape} ${cg.valueSymbol(target)}(${[`ptr ${self}`, ...args].join(", ")})`;
          const chosen = owning
            ? (cg: Mut<H>) =>
                new Dynamic(cg).giveUp(target, type, upcasts, owner)
            : undefined;
          new Transfers(cg).unwinding(line, raw, chosen);
          if (owning) new Dynamic(cg).giveUp(target, type, upcasts, owner);
          const part2 = cg.inst(target).returns;
          const part3 = cg.inst(target).throws!;
          result = new Dynamic(cg).failedOut(shape, raw, part2, part3, m);
        } else if (
          cg.inst(target).throws !== undefined &&
          cg.bodyAt(target).closure !== undefined
        ) {
          // A closure that throws stored as a callable that doesn't is one given to JS, whose error
          // goes to JS as an exception.
          const shape = cg.resultType(target);
          const raw = cg.temp();
          const line = `call ${shape} ${cg.valueSymbol(target)}(${[`ptr ${self}`, ...args].join(", ")})`;
          new Transfers(cg).unwinding(line, raw);
          const part8 = cg.inst(target).returns;
          const part9 = cg.inst(target).throws!;
          result = new Dynamic(cg).raisedIntoJs(
            shape,
            raw,
            part8,
            part9,
            returns,
          );
        } else {
          const chosen2 = owning
            ? (cg: Mut<H>) =>
                new Dynamic(cg).giveUp(target, type, upcasts, owner)
            : undefined;
          result = new Transfers(cg).invoke(
            target,
            self,
            args,
            undefined,
            new Hooks<H>(chosen2, undefined),
          );
        }
        if (result === undefined || m.returns === "void") {
          if (result !== undefined) {
            const part4 = cg.inst(target).returns;
            cg.dispose(result, part4);
          }
          give(cg, undefined);
          return;
        }
        // A result narrowed to what the interface gives drops the parts it leaves out.
        const part = cg.inst(target).returns;
        const [start, end] = [cg.bodyAt(target).start, cg.bodyAt(target).end];
        const at: Span = { start, end };
        const kept = new Transfers(cg).resultAs(result, part, m.returns, at);
        give(cg, kept);
      },
      m.params.map((p, i) => `${this.host.llvm(p)} %a${i}`),
    );
    return name;
  }

  // A slot's call of a closure given to JS that throws, once it gave `raw`, of `shape`: a failure
  // leaves its error pending as a JS value, which JS throws once the slot returns nothing; otherwise
  // its value is left for the slot to give.
  raisedIntoJs(
    this: Mut<this>,
    shape: string,
    raw: string,
    gives: Type,
    thrown: Type,
    returns: string,
  ): string | undefined {
    const [failed, bad, ok, error] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.temp(),
    ];
    this.host.emit(`${failed} = extractvalue ${shape} ${raw}, 0`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    this.host.emit(`${error} = extractvalue ${shape} ${raw}, 2`);
    const box = this.host.thrownToJs(error, thrown);
    this.host.emit(`call void @fsh_rt_js_raise(ptr ${box})`);
    this.host.emit(
      returns === "void" ? "ret void" : `ret ${returns} zeroinitializer`,
    );
    this.host.startBlock(ok);
    if (gives === "void") return undefined;
    const got = this.host.temp();
    this.host.emit(`${got} = extractvalue ${shape} ${raw}, 1`);
    return got;
  }

  // A throwing slot's result once its call gave `raw`, of `shape`: a failure returns at once,
  // its error converted to the slot's; otherwise its value is left for the slot to give.
  failedOut(
    this: Mut<this>,
    shape: string,
    raw: string,
    gives: Type,
    thrown: Type,
    m: Ref<Method>,
  ): string | undefined {
    const returns = this.host.throwing(m.returns, m.throws!);
    const [failed, bad, ok, error, failure, made] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${failed} = extractvalue ${shape} ${raw}, 0`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    this.host.emit(`${error} = extractvalue ${shape} ${raw}, 2`);
    this.host.emit(`${failure} = insertvalue ${returns} undef, i1 true, 0`);
    // An error narrowed to what the slot throws drops the parts it leaves out.
    const kept = this.transfers().resultAs(error, thrown, m.throws!, {
      start: 0,
      end: 0,
    });
    const line = `${made} = insertvalue ${returns} ${failure}, ${this.host.llvm(m.throws!)} ${kept}, 2`;
    this.host.emit(line);
    this.host.emit(`ret ${returns} ${made}`);
    this.host.startBlock(ok);
    if (gives === "void") return undefined;
    const got = this.host.temp();
    this.host.emit(`${got} = extractvalue ${shape} ${raw}, 1`);
    return got;
  }

  // Returns from a throwing slot with a value, or none, that didn't fail.
  succeeded(this: Mut<this>, m: Ref<Method>, v: string | undefined) {
    const returns = this.host.throwing(m.returns, m.throws!);
    let made = this.host.temp();
    this.host.emit(`${made} = insertvalue ${returns} undef, i1 false, 0`);
    if (v !== undefined) {
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${returns} ${made}, ${this.host.llvm(m.returns)} ${v}, 1`,
      );
      made = next;
    }
    this.host.emit(`ret ${returns} ${made}`);
  }

  // The slot of a stored callable held in one that throws more: the held one's call, its result
  // or its error passed on as this one's.
  relayThunk(
    this: Mut<this>,
    name: string,
    inner: DynType,
    m: Ref<Method>,
  ): string {
    const held = copyMethod(
      this.host.tables.typing.rec(this.host.tables.typing.rec(inner).of)
        .methods[0]!,
    );
    const gives =
      this.host.tables.typing.promiseElement(held.returns) !== undefined
        ? (this.host.tables.typing.stored(held.returns) as DynType)
        : held.returns;
    // A Promise where nothing is wanted is started.
    const starts = m.returns === "void" && gives !== held.returns;
    this.thunk(
      name,
      m.throws !== undefined ? this.host.throwing(m.returns, m.throws) : "void",
      (cg) => {
        const [dyn, data, table] = [cg.temp(), cg.temp(), cg.temp()];
        cg.emit(`${dyn} = load ${DYN}, ptr %p`);
        cg.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
        cg.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
        const fn = new Dynamic(cg).vslot(table, 0);
        const shape =
          held.throws !== undefined
            ? cg.throwing(gives, held.throws)
            : gives === "void"
              ? "void"
              : cg.llvm(gives);
        const raw = shape === "void" ? undefined : cg.temp();
        new Transfers(cg).unwinding(
          `call ${shape} ${fn}(ptr ${data}${m.params.map((p, i) => `, ${cg.llvm(p)} %a${i}`).join("")})`,
          raw,
        );
        const got =
          held.throws !== undefined
            ? new Dynamic(cg).failedOut(shape, raw!, gives, held.throws, m)
            : raw;
        const chosen =
          got === undefined || m.returns === "void"
            ? undefined
            : cg.convert(got, held.returns, m.returns);
        if (starts) new Dynamic(cg).startTask(got!, gives as DynType, "null");
        if (m.throws !== undefined) new Dynamic(cg).succeeded(m, chosen);
        else cg.emit("ret void");
      },
      m.params.map((p, i) => `${this.host.llvm(p)} %a${i}`),
    );
    return name;
  }

  // A slot giving a `Promise<T>`: the future the method or async arrow makes, its frame holding
  // the block (a method's object, borrowed) or a copy of the closure, then the arguments, boxed.
  futureThunk(
    this: Mut<this>,
    name: string,
    type: Type,
    m: Ref<Method>,
    target: InstanceId,
  ): string {
    const closure = this.host.bodyAt(target).closure !== undefined;
    const to = closure
      ? (this.host.tables.typing.stored(m.returns) as DynType)
      : this.host.tables.typing.lentPromise(
          this.host.tables.typing.promiseElement(m.returns)!,
        );
    const params = m.params.map((p, i) => `${this.host.llvm(p)} %a${i}`);
    this.thunk(
      name,
      DYN,
      (cg) => {
        const [made, future] = new Dynamic(cg).slotFuture(type, m, target);
        const line2 = `ret ${DYN} ${cg.box(made, future, to)}`;
        cg.emit(line2);
      },
      [...params],
    );
    return name;
  }

  private givesFuture(this: Mut<this>, target: InstanceId): boolean {
    if (this.host.inst(target).future !== undefined) return true;
    const returns = this.host.inst(target).returns;
    const r = this.host.recOf(returns);
    return (
      r?.kind === "future" ||
      (r?.kind === "dyn" &&
        this.host.tables.typing.promiseElement(r.of) !== undefined)
    );
  }

  // An async function stored as one giving nothing: what it makes is a task of its own, started at
  // each call as JavaScript starts one, its first part run before the call returns.
  private startTask(
    this: Mut<this>,
    made: string,
    future: FutureType | DynType,
    site: string,
  ): void {
    const [poll, drop, dropOutput] = this.host.taskGlue(future, true);
    const held = this.host.llvm(future);
    const [frame, task] = [this.host.alloca(held), this.host.temp()];
    this.host.emit(`store ${held} ${made}, ptr ${frame}`);
    const taskName = this.host.taskName(future);
    const shape = this.futures().boxedShape(future);
    this.transfers().unwinding(
      `call ptr @fsh_rt_spawn_now(ptr ${poll}, ptr ${drop}, ptr ${dropOutput}, ptr ${frame}, i64 ${this.host.sizeOf(held)}, i64 ${this.host.sizeOf(this.host.pollType(shape))}, ptr ${taskName}, ptr ${site})`,
      task,
    );
    this.host.emit(`call void @fsh_rt_handle_drop(ptr ${task})`);
  }

  // The future a slot's method or async arrow makes from what the slot is given, and its type.
  private slotFuture(
    this: Mut<this>,
    type: Type,
    m: Ref<Method>,
    target: InstanceId,
  ): [string, FutureType | DynType] {
    const closure = this.host.bodyAt(target).closure !== undefined;
    const params = m.params.map((p, i) => `${this.host.llvm(p)} %a${i}`);
    const taken = closure
      ? this.host.bodyAt(target).params.length
      : m.params.length;
    for (let i: usize = taken; i < m.params.length; i++)
      this.host.dispose(`%a${i}`, m.params[i]!);
    let made: string;
    let future: FutureType | DynType;
    if (this.host.inst(target).future !== undefined) {
      future = this.host.inst(target).future!;
      let frame = this.host.temp();
      if (closure) {
        const env = this.host.temp();
        const part2 = this.host.inst(target).closure!;
        const line3 = `${env} = load ${this.host.llvm(part2)}, ptr %p`;
        this.host.emit(line3);
        const part = this.host.inst(target).closure!;
        const part3 = this.host.inst(target).closure!;
        const line = `${frame} = insertvalue ${this.host.llvm(future)} zeroinitializer, ${this.host.llvm(part3)} ${this.host.copied(env, part)}, 1`;
        this.host.emit(line);
      } else {
        const owner = this.host.bodyAt(target).owner;
        const r = this.host.recOf(type);
        const self =
          r?.kind === "class" && owner !== undefined && owner !== type
            ? this.host.upcast("%p", type as ClassType, owner)
            : "%p";
        this.host.emit(
          `${frame} = insertvalue ${this.host.llvm(future)} zeroinitializer, ptr ${self}, 1`,
        );
      }
      let iAt: usize = 0;
      for (const p of [
        ...params.slice(0, taken as i64),
        ...this.leftOut(target, m.params.length),
      ]) {
        const i = iAt;
        iAt++;
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${this.host.llvm(future)} ${frame}, ${p}, ${i + 2}`,
        );
        frame = next;
      }
      made = frame;
    } else {
      future = this.host.inst(target).returns as FutureType | DynType;
      const args = [
        ...params.slice(0, taken as i64),
        ...this.leftOut(target, m.params.length),
      ];
      const throws = this.host.inst(target).throws;
      if (throws === undefined)
        made = this.transfers().invoke(target, "%p", args)!;
      else {
        // What it throws before it gives its Promise is the call's own error, or JS's when it is
        // given to JS, which takes no function giving a Promise.
        const shape = this.host.resultType(target);
        const raw = this.host.temp();
        const line = `call ${shape} ${this.host.valueSymbol(target)}(${["ptr %p", ...args].join(", ")})`;
        this.transfers().unwinding(line, raw);
        made =
          m.throws !== undefined
            ? this.failedOut(shape, raw, future, throws, m)!
            : this.raisedIntoJs(shape, raw, future, throws, "void")!;
      }
    }
    return [made, future];
  }

  // A field's slot: a copy of the field, or what the getter supplying it gives.
  fieldThunk(
    this: Mut<this>,
    name: string,
    type: Type,
    f: Ref<Field>,
    getter: InstanceId | undefined,
  ): string {
    this.thunk(name, this.host.llvm(f.type), (cg) => {
      if (getter !== undefined) {
        const owner = cg.bodyAt(getter).owner;
        const r = cg.recOf(type);
        const self =
          r?.kind === "class" && owner !== undefined && owner !== type
            ? cg.upcast("%p", type as ClassType, owner)
            : "%p";
        const invoke2 = new Transfers(cg).invoke(getter, self, [])!;
        const part = cg.inst(getter).returns;
        const [start, end] = [cg.bodyAt(getter).start, cg.bodyAt(getter).end];
        const at: Span = { start, end };
        const kept = new Transfers(cg).resultAs(invoke2, part, f.type, at);
        const line = `ret ${cg.llvm(f.type)} ${kept}`;
        cg.emit(line);
        return;
      }
      const holder = type as ObjectType | ClassType;
      const stored = cg.tables.typing.field(holder, f.name);
      if (stored === undefined) {
        const empty = new Conversions(cg).noField(f.type);
        cg.emit(`ret ${cg.llvm(f.type)} ${empty}`);
        return;
      }
      const own = stored.type;
      const [at, v] = [cg.temp(), cg.temp()];
      cg.emit(
        `${at} = getelementptr ${cg.llvm(holder)}, ptr %p, i32 0, ${cg.tables.typing
          .fieldPath(holder, f.name)
          .map((i) => `i32 ${i}`)
          .join(", ")}`,
      );
      cg.emit(`${v} = load ${cg.llvm(own)}, ptr ${at}`);
      const copied2 = cg.copied(v, own);
      // A copy narrowed to what the interface gives drops the parts it leaves out.
      const kept = new Transfers(cg).resultAs(copied2, own, f.type, {
        start: 0,
        end: 0,
      });
      const line2 = `ret ${cg.llvm(f.type)} ${kept}`;
      cg.emit(line2);
    });
    return name;
  }

  // The type a setter takes, which may be wider than what its getter gives.
  private taken(this: Mut<this>, setter: InstanceId): Type {
    const params = this.host.bodyAt(setter).params.slice(0, 1);
    const local = this.host.inst(setter).locals.get(params[0]!)!;
    return this.host.loc(local).type;
  }

  // A slot writing a field through a Dyn: the field where the value keeps it, dropping what it
  // held, or the class's setter. A field given by a getter alone can't be written, which a Dyn
  // only finds out once it holds the value.
  fieldSetThunk(
    this: Mut<this>,
    name: string,
    type: Type,
    f: Ref<Field>,
    setter: InstanceId | undefined,
    getter: InstanceId | undefined,
  ): string {
    const takes = setter !== undefined ? this.taken(setter) : f.type;
    this.thunk(
      name,
      "void",
      (cg) => {
        const r = cg.recOf(type);
        if (setter !== undefined) {
          const owner = cg.bodyAt(setter).owner;
          const self =
            r?.kind === "class" && owner !== undefined && owner !== type
              ? cg.upcast("%p", type as ClassType, owner)
              : "%p";
          // What the setter takes less of, the thunk drops.
          const [start, end] = [cg.bodyAt(setter).start, cg.bodyAt(setter).end];
          const at: Span = { start, end };
          const converted = new Transfers(cg).resultAs("%v", f.type, takes, at);
          const given = `${cg.llvm(takes)} ${converted}`;
          new Transfers(cg).invoke(setter, self, [given]);
          cg.emit("ret void");
          return;
        }
        if (getter !== undefined) {
          const start = cg.bodyAt(getter).start;
          const end = cg.bodyAt(getter).end;
          const at = cg.where({ start, end });
          const message = `panicked at ${at}:\ncannot set '${f.name}' through a Dyn: '${cg.tables.typing.show(type)}' gives it with a getter alone\n`;
          const text = cg.cString(message);
          const line = `call void @fsh_rt_panic(ptr ${text})`;
          new Transfers(cg).unwinding(line);
          cg.emit("unreachable");
          return;
        }
        const holder = type as ObjectType | ClassType;
        const stored = cg.tables.typing.field(holder, f.name);
        if (stored === undefined) {
          const message = `panicked:\ncannot set '${f.name}' through a Dyn: '${cg.tables.typing.show(type)}' leaves it out\n`;
          const text = cg.cString(message);
          const line = `call void @fsh_rt_panic(ptr ${text})`;
          new Transfers(cg).unwinding(line);
          cg.emit("unreachable");
          return;
        }
        const own = stored.type;
        const at = cg.temp();
        cg.emit(
          `${at} = getelementptr ${cg.llvm(holder)}, ptr %p, i32 0, ${cg.tables.typing
            .fieldPath(holder, f.name)
            .map((i) => `i32 ${i}`)
            .join(", ")}`,
        );
        const value = cg.convert("%v", f.type, own);
        const old = cg.temp();
        if (cg.needsDrop(own))
          cg.emit(`${old} = load ${cg.llvm(own)}, ptr ${at}`);
        cg.emit(`store ${cg.llvm(own)} ${value}, ptr ${at}`);
        if (cg.needsDrop(own)) cg.dispose(old, own);
        cg.emit("ret void");
      },
      [`${this.host.llvm(f.type)} %v`],
    );
    return name;
  }

  // A field written through a Dyn: through its slot after the getters'.
  dynSet(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    v: string,
  ): void {
    const t = this.host.referent(this.host.typeAt(e.object)!) as DynType;
    const of = this.host.tables.typing.rec(t).of;
    const methods = this.host.tables.typing.rec(of).methods.length;
    const fields = this.host.tables.typing
      .rec(of)
      .fields.map((f) => copyField(f));
    const at = fields.findIndex((f) => f.name === e.name) as usize;
    const type = fields[at]!.type;
    const [data, table] = this.opened(e.object, false);
    const fn = this.vslot(table, methods + fields.length + at);
    const held = this.host.holding(v, type);
    this.host.letGo(v, held);
    this.transfers().unwinding(
      `call void ${fn}(ptr ${data}, ${this.host.llvm(type)} ${v})`,
    );
  }

  // `d.clone()`: a new Dyn with the clone its vtable gives, or a panic when its value can't be.
  dynCloned(this: Mut<this>, e: Ref<Span>, object: Ref<Expr>): string {
    const dyn = this.host.temp();
    const line = `${dyn} = load ${DYN}, ptr ${this.host.receiver(object, false)}`;
    this.host.emit(line);
    const [data, table, at, fn, none, made, copy, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
    this.host.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
    this.host.emit(`${at} = getelementptr ptr, ptr ${table}, i64 2`);
    this.host.emit(`${fn} = load ptr, ptr ${at}`);
    this.host.emit(`${none} = icmp eq ptr ${fn}, null`);
    new Lowering(this.host).panicIf(
      none,
      "this Dyn's value can't be cloned: its type holds an Atomic, a Lock, a JoinHandle or something else changed or awaited in one place",
      e,
    );
    // A class's own clone may panic.
    this.transfers().unwinding(`call ptr ${fn}(ptr ${data})`, made);
    this.host.emit(`${copy} = insertvalue ${DYN} ${dyn}, ptr ${made}, 0`);
    this.host.emit(`${result} = insertvalue ${DYN} ${copy}, ptr ${table}, 1`);
    return result;
  }

  // A Dyn's block and vtable, for a call or a field read through it.
  opened(this: Mut<this>, object: Ref<Expr>, take: boolean): [string, string] {
    const dyn = take ? this.transfers().owned(object) : this.host.temp();
    if (!take) {
      const line = `${dyn} = load ${DYN}, ptr ${this.host.receiver(object, false)}`;
      this.host.emit(line);
    }
    const [data, table] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
    this.host.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
    return [data, table];
  }

  // The function in the slot of the vtable a `const` Dyn was declared with, when its value was
  // boxed where it was declared: the Dyn can't be given another, so the call needn't read it.
  knownSlot(this: Mut<this>, object: Ref<Expr>, i: usize): string | undefined {
    // An Option a link of an optional chain reads through may hold no Dyn at all.
    if (object.kind !== "ident" || this.host.unwraps(object)) return undefined;
    const local = this.host.localAt(object);
    const table =
      local === undefined ? undefined : this.host.knownTables.get(local);
    const slots =
      table === undefined ? undefined : this.host.vtableSlots.get(table);
    const slot = slots === undefined ? undefined : slots[3 + i];
    return slot === undefined || slot === "null" ? undefined : slot;
  }

  // The function in a vtable's slot after its drop, copy and clone.
  vslot(this: Mut<this>, table: string, i: usize): string {
    const [at, fn] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${at} = getelementptr ptr, ptr ${table}, i64 ${3 + i}`);
    this.host.emit(`${fn} = load ptr, ptr ${at}`);
    return fn;
  }

  // A method call through a Dyn: one taking its object over takes the Dyn.
  // A stored callable's call is its one method's, on the callee itself.
  dynCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Expr>,
  ): string | undefined {
    const via = this.host.tables.dynCalls.get(e)!.callable;
    // The callee as rebuilt, which carries what checking decided of it, as a redundant `!`.
    if (via !== undefined)
      return this.dynCallOn(e, via.id === callee.id ? callee : cloneExpr(via));
    return this.dynCallOn(e, callee.kind === "member" ? callee.object : callee);
  }

  dynCallOn(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    object: Ref<Expr>,
  ): string | undefined {
    const info = this.host.tables.dynCalls.get(e)!;
    const optional = this.host.cur().optionalCallables?.get(e);
    if (optional !== undefined)
      return this.optionalCallableCall(e, object, optional, info.index);
    const t = this.host.referent(this.host.valueType(object)) as DynType;
    const m = copyMethod(
      this.host.tables.typing.rec(this.host.tables.typing.rec(t).of).methods[
        info.index
      ]!,
    );
    const [data, table] = this.opened(object, info.owned);
    const fn =
      this.knownSlot(object, info.index) ?? this.vslot(table, info.index);
    const called = (cg: Mut<H>) => new Dynamic(cg).dynInvoke(e, m, fn, data);
    if (this.host.tables.optionalCalls.has(e))
      return this.slotted(e, fn, m.returns, called);
    const v = called(this.host);
    const gives = this.host.tables.typing.stored(m.returns);
    if (v !== undefined && v !== "" && this.host.typed(e)) {
      const to = this.host.typeAt(e)!;
      if (to !== gives)
        return this.transfers().resultAs(v!, gives, to, {
          start: e.start,
          end: e.end,
        });
    }
    return this.transfers().chained(e, v, gives);
  }

  // `f?.(x)` on an Option of a stored callable: the call when one is there, the empty Option or
  // nothing when it isn't. The Option is read in place; the callable stays its.
  optionalCallableCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    object: Ref<Expr>,
    union: UnionType,
    index: usize,
  ): string | undefined {
    const member = this.host.tables.typing
      .rec(union)
      .members.find((m) => m !== "null")!;
    const dyn = this.host.referent(member) as DynType;
    const m = copyMethod(
      this.host.tables.typing.rec(this.host.tables.typing.rec(dyn).of).methods[
        index
      ]!,
    );
    // A field the caller stores as the callable alone is read as the Option the callee sees.
    const stored = this.host.lendable(object, true)
      ? this.host.stored(object)
      : undefined;
    let held: string;
    if (
      stored !== undefined &&
      this.host.kindOf(this.host.referent(stored)) !== "union"
    )
      held = this.host.value(object, false);
    else {
      held = this.host.temp();
      const line = `${held} = load ${this.host.llvm(union)}, ptr ${this.host.receiver(object, false)}`;
      this.host.emit(line);
    }
    const empty: Type[] = ["null"];
    const none = new Conversions(this.host).holds(held, union, empty);
    return this.whenPresent(e, none, m.returns, (cg) => {
      let d = cg.convert(held, union, member);
      if (cg.isRef(member)) {
        const loaded = cg.temp();
        cg.emit(`${loaded} = load ${DYN}, ptr ${d}`);
        d = loaded;
      }
      const [data, table] = [cg.temp(), cg.temp()];
      cg.emit(`${data} = extractvalue ${DYN} ${d}, 0`);
      cg.emit(`${table} = extractvalue ${DYN} ${d}, 1`);
      const fn = new Dynamic(cg).vslot(table, index);
      return new Dynamic(cg).dynInvoke(e, m, fn, data);
    });
  }

  dynInvoke(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    m: Ref<Method>,
    fn: string,
    data: string,
  ): string | undefined {
    const args = e.args
      .map(
        (a, i) =>
          `, ${this.host.llvm(m.params[i as usize]!)} ${this.transfers().owned(a)}`,
      )
      .join("");
    // A `Promise<T>` comes back as its boxed future.
    const gives =
      this.host.tables.typing.promiseElement(m.returns) !== undefined
        ? this.transfers().linkedCall(e)
          ? this.host.tables.typing.stored(m.returns)
          : this.host.typeAt(e)!
        : m.returns;
    const returns =
      m.throws !== undefined
        ? this.host.throwing(gives, m.throws)
        : gives === "void"
          ? "void"
          : this.host.llvm(gives);
    const made = returns === "void" ? undefined : this.host.temp();
    this.transfers().unwinding(
      `call ${returns} ${fn}(ptr ${data}${args})`,
      made,
    );
    const result =
      m.throws !== undefined
        ? this.transfers().unpacked(
            returns,
            made!,
            gives,
            e,
            new Hooks<H>(undefined, undefined),
            true,
          )
        : made;
    if (
      result !== undefined &&
      result !== "" &&
      !this.host.typed(e) &&
      this.host.needsDrop(gives)
    )
      this.host.pending.push({ v: result, type: gives });
    return result;
  }

  // Whether an optional method is there: known for a type parameter's instance, and through a
  // Dyn, whether its slot is filled.
  presence(this: Mut<this>, e: Ref<Expr>): string {
    const test = this.host.tables.presenceTests.get(e)!;
    const { object, name, when } = test;
    const t = this.host.referent(this.host.valueType(object));
    if (this.host.kindOf(t) !== "dyn") {
      this.ranFor(object);
      return String(this.host.cur().absent?.has(e) === true ? !when : when);
    }
    const [, table] = this.opened(object, false);
    const fn = this.vslot(
      table,
      this.host.tables.typing
        .rec(this.host.tables.typing.rec(t as DynType).of)
        .methods.findIndex((m) => m.name === name) as usize,
    );
    const result = this.host.temp();
    this.host.emit(`${result} = icmp ${when ? "ne" : "eq"} ptr ${fn}, null`);
    return result;
  }

  // A receiver whose method is known present or absent still runs, as JavaScript reads it, unless
  // it is a place, whose reading does nothing; a value it makes is dropped.
  ranFor(this: Mut<this>, object: Ref<Expr>): void {
    if (isPlace(object)) return;
    const v = this.host.evaluate(object);
    if (this.host.fresh(object))
      this.host.pending.push({ v, type: this.host.typeAt(object)! });
  }

  // `d.m?.()` through a Dyn: the empty Option when the type left the method out, its slot empty.
  slotted(
    this: Mut<this>,
    e: Ref<Expr>,
    fn: string,
    gives: Type,
    called: (cg: Mut<H>) => string | undefined,
  ): string | undefined {
    const missing = this.host.temp();
    this.host.emit(`${missing} = icmp eq ptr ${fn}, null`);
    return this.whenPresent(e, missing, gives, called);
  }

  // `called` run when `missing` is false; the empty Option in its place otherwise.
  whenPresent(
    this: Mut<this>,
    e: Ref<Expr>,
    missing: string,
    gives: Type,
    called: (cg: Mut<H>) => string | undefined,
  ): string | undefined {
    const type = this.host.typeAt(e);
    const lent = type !== undefined && this.host.tables.typing.holdsRef(type);
    let kept: { slot: string; type: Type }[] = [];
    const [some, none, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${missing}, label %${none}, label %${some}`);
    this.host.startBlock(some);
    const mark = this.host.pending.length;
    const got = called(this.host);
    const wrapped =
      got !== undefined && type !== undefined
        ? this.host.convert(got, gives, type)
        : undefined;
    if (lent) this.transfers().hoistPending(mark, kept);
    else this.transfers().settle(mark);
    const someEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(none);
    const empty =
      wrapped !== undefined && type !== undefined
        ? this.host.convert("zeroinitializer", "null", type)
        : undefined;
    const noneEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    let result: string | undefined = undefined;
    if (wrapped !== undefined && type !== undefined && empty !== undefined) {
      result = this.host.temp();
      this.host.emit(
        `${result} = phi ${this.host.llvm(type)} [ ${wrapped}, %${someEnd} ], [ ${empty}, %${noneEnd} ]`,
      );
    }
    this.transfers().repushPending(kept);
    return result;
  }

  // A field read through a Dyn: a copy, through its slot after the methods'.
  dynField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): string {
    const get2 = this.host.typeAt(e.object)!;
    const t = this.host.referent(get2) as DynType;
    const [data, table] = this.opened(e.object, false);
    const fn = this.vslot(
      table,
      this.host.tables.typing.rec(this.host.tables.typing.rec(t).of).methods
        .length +
        (this.host.tables.typing
          .rec(this.host.tables.typing.rec(t).of)
          .fields.findIndex((f) => f.name === e.name) as usize),
    );
    const result = this.host.temp();
    const get3 = this.host.typeAt(e)!;
    const line = `${result} = call ${this.host.llvm(get3)} ${fn}(ptr ${data})`;
    this.host.emit(line);
    return result;
  }

  // A function dropping one value where it lives, for a channel to drop what it still holds.
  elementDrop(this: Mut<this>, type: Type): string {
    const made = this.host.elementDrops.get(type);
    if (made !== undefined && made !== "") return made;
    const described2 = this.host.tables.typing.described(type);
    const name = `@fsh.element.drop.${this.host.stableId("element.drop", described2, typeOwner(type))}`;
    this.host.elementDrops.set(type, name);
    // The function being emitted keeps what it has pending and its scopes while this one is made.
    const saved = this.host.setAsideBody();
    const old = this.host.temp();
    this.host.droppedAt("%p", old, type);
    this.host.emit("ret void");
    this.host.out.push(
      `define internal void ${name}(ptr %p) unnamed_addr ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUpBody(saved);
    return name;
  }

  // A shared value's block: its count, an Rc's its strong and weak counts, then what a Lock of
  // its value would be.
  sharedBlock(this: Mut<this>, t: SharedType): string {
    const interiorType2 = this.host.tables.typing.interiorType(
      "Lock",
      this.host.tables.typing.rec(t).of,
    );
    return `{ ${this.host.tables.typing.rec(t).which === "shared" ? "i64" : "[2 x i64]"}, ${this.host.llvm(interiorType2)} }`;
  }

  // `shared(v)` or `new Rc(v)`: a new block with one count, holding v. `new Weak<T>()` has none.
  sharedNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
    t: SharedType,
  ): string {
    if (this.host.tables.typing.rec(t).which === "Weak") return "null";
    const v = this.transfers().owned(e.args![0]!);
    const [end, size, block, at] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const line = `${end} = getelementptr ${this.sharedBlock(t)}, ptr null, i64 1`;
    this.host.emit(line);
    this.host.emit(`${size} = ptrtoint ptr ${end} to i64`);
    this.host.emit(
      `${block} = call ptr @fsh_rt_${this.host.tables.typing.rec(t).which === "Rc" ? "rc" : "shared"}_new(i64 ${size})`,
    );
    if (
      !this.host.release &&
      this.host.tables.typing.rec(t).which === "shared"
    ) {
      const word = this.host.temp();
      const line3 = `${word} = getelementptr ${this.sharedBlock(t)}, ptr ${block}, i32 0, i32 1, i32 0`;
      this.host.emit(line3);
      const free = this.host.lockWord(true, { start: e.start, end: e.end });
      this.host.emit(`store i32 ${free}, ptr ${word}`);
    }
    const line2 = `${at} = getelementptr ${this.sharedBlock(t)}, ptr ${block}, i32 0, i32 1, i32 1`;
    this.host.emit(line2);
    this.host.emit(
      `store ${this.host.llvm(this.host.tables.typing.rec(t).of)} ${v}, ptr ${at}`,
    );
    return block;
  }

  // `rc.downgrade()`, a Weak sharing the block, and `w.upgrade()`, an Rc of it while its value
  // is alive, or else null.
  countedCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const block = this.host.temp();
    const line = `${block} = load ptr, ptr ${this.host.receiver(callee.object, false)}`;
    this.host.emit(line);
    if (callee.name === "downgrade") {
      this.host.emit(`call void @fsh_rt_weak_retain(ptr ${block})`);
      return block;
    }
    const option = this.host.typeAt(e) as UnionType;
    const [rc, alive, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${rc} = call ptr @fsh_rt_rc_upgrade(ptr ${block})`);
    this.host.emit(`${alive} = icmp ne ptr ${rc}, null`);
    const some = this.host.convert(
      rc,
      this.host.tables.typing.rec(option).members.find((m) => m !== "null")!,
      option,
    );
    const none = this.host.convert("zeroinitializer", "null", option);
    this.host.emit(
      `${result} = select i1 ${alive}, ${this.host.llvm(option)} ${some}, ${this.host.llvm(option)} ${none}`,
    );
    return result;
  }

  // Panics when an `update` whose callback could replace part of a shared value runs as a disposer
  // reads that value where a const holds it.
  notDisposing(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    t: SharedType,
    block: string,
  ): void {
    const of = this.host.tables.typing.rec(t).of;
    const target = this.host.callOf(e.args[0]!)!;
    if (!this.host.dropRuns(of) || !this.replaces(target)) return;
    const [count, disposing] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${count} = load atomic i64, ptr ${block} acquire, align 8`);
    this.host.emit(`${disposing} = icmp sge i64 ${count}, ${DISPOSING}`);
    new Lowering(this.host).panicIf(
      disposing,
      "this value is being disposed, so an `update` can't change what its disposer may be reading",
      { start: e.start, end: e.end },
    );
  }

  // Whether an `update`'s callback may free something its parameter holds: one that changes it other
  // than by assigning fields of plain values. A string or bigint is counted, so one being read lives
  // on.
  private replaces(this: Mut<this>, target: InstanceId): boolean {
    const params = this.host.bodyAt(target).params.clone();
    if (params.length === 0) return false;
    const p: Ref<Param> = params[0]!;
    const local = this.host.inst(target).locals.get(p);
    if (p.pattern.kind !== "ident" || local === undefined) return true;
    const name = p.pattern.name;
    if (assignedNames(this.host.statementsAt(target)).has(name)) return true;
    if (!this.host.tables.changed.has(local)) return false;
    if (this.host.inst(target).setters.size > 0) return true;
    let others = 0;
    const body = this.host.statementsAt(target).slice();
    walk({ of: "stmts", node: body }, (n) => {
      // A pattern, in place or as a loop's target, may assign any field.
      if (n.of === "pattern" && n.node.kind === "expr") others++;
      if (n.of !== "expr") return;
      const x: Ref<Expr> = n.node;
      if (x.kind === "ident" && x.name === name) others++;
      if (this.plainField(target, x, name)) others--;
      if (x.kind === "call" && this.plainField(target, x.callee, name))
        others++;
    });
    return others !== 0;
  }

  // Whether an expression is a field reached from the variable `name` by fields alone, the first on
  // the way that is a plain value.
  private plainField(
    this: Mut<this>,
    target: InstanceId,
    x: Ref<Expr>,
    name: string,
  ): boolean {
    if (x.kind !== "member" || !this.fieldOf(target, x, name)) return false;
    const plain = (e: Ref<Expr>): boolean => {
      const t = this.host.inst(target).types.get(e);
      return (
        t === "string" ||
        t === "bigint" ||
        (t !== undefined && !this.host.needsDrop(t))
      );
    };
    return plain(x) && (x.object.kind === "ident" || !plain(x.object));
  }

  private fieldOf(
    this: Mut<this>,
    target: InstanceId,
    x: Ref<Expr>,
    name: string,
  ): boolean {
    if (x.kind === "ident") return x.name === name;
    return (
      x.kind === "member" &&
      !this.host.inst(target).calls.has(x) &&
      this.fieldOf(target, x.object, name)
    );
  }

  // `update`: the callback runs with a pointer to what the Lock holds, between taking and
  // releasing its word; an RwLock's `read` or `update` takes its word's read or write side.
  // The callback's captures are made before the lock is taken.
  lockUpdate(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    t: InteriorType,
    at: string,
    rc = false,
  ): string | undefined {
    const callback: Ref<Expr> = e.args[0]!;
    // The callback's value lives in a slot it is called through; what it leaves of its captures
    // is dropped after it, as at any closure's call.
    const made = this.host.typeAt(callback)!;
    const env = this.host.alloca(this.host.llvm(made));
    const line = `store ${this.host.llvm(made)} ${this.transfers().owned(callback)}, ptr ${env}`;
    this.host.emit(line);
    let leftovers: ((cg: Mut<H>) => void) | undefined;
    if (this.host.needsDrop(made)) {
      leftovers = (cg: Mut<H>) => {
        const unstash2 = new Futures(cg).unstash(env, made);
        cg.dispose(unstash2, made);
      };
    } else {
      leftovers = undefined;
    }
    if (e.callee.kind === "member" && e.callee.name === "tryLock")
      return this.lockTry(e, t, at, env, leftovers);
    const reading = e.callee.kind === "member" && e.callee.name === "read";
    if (rc) this.host.borrowRc(at, { start: e.start, end: e.end }, reading);
    else
      this.host.takeLock(
        at,
        { start: e.start, end: e.end },
        this.host.tables.typing.rec(t).which === "Lock"
          ? "fsh_rt_lock"
          : reading
            ? "fsh_rt_read_lock"
            : "fsh_rt_write_lock",
      );
    const inside = this.host.temp();
    this.host.emit(
      `${inside} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 1`,
    );
    const target = this.host.callOf(callback)!;
    const chosen: string[] =
      this.host.bodyAt(target).params.length > 0 ? [`ptr ${inside}`] : [];
    const result = this.transfers().invoke(
      target,
      env,
      chosen,
      exprKey(e),
      new Hooks<H>(leftovers, undefined),
    );
    this.host.emit(
      `call void @${rc ? (reading ? "fsh_rt_rc_read_end" : "fsh_rt_rc_write_end") : reading ? "fsh_rt_read_unlock" : "fsh_rt_unlock"}(ptr ${at})`,
    );
    const returns = this.host.inst(target).returns;
    if (
      result !== undefined &&
      result !== "" &&
      !this.host.typed(e) &&
      this.host.needsDrop(returns)
    )
      this.host.pending.push({ v: result, type: returns });
    return this.transfers().chained(e, result, returns);
  }

  // 'tryLock': the callback runs as in 'update' when the word is free now. When another thread or
  // an 'update' running here holds it, the callback is dropped uncalled and gives false or null.
  lockTry(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    t: InteriorType,
    at: string,
    env: string,
    leftovers: ((cg: Mut<H>) => void) | undefined,
  ): string {
    const span = { start: e.start, end: e.end };
    const lock = this.host.tables.typing.rec(t).which === "Lock";
    // In an optional chain, what the call itself gives, before the chain's Option.
    const callback = this.host.inst(this.host.callOf(e.args[0]!)!).returns;
    const gives = !this.transfers().linkedCall(e)
      ? this.host.typeAt(e)!
      : callback === "void"
        ? "boolean"
        : this.host.tables.typing.unionType([callback, "null"]);
    const [taken, poisoned, free, inside, got] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [run, busy, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const slot = this.host.alloca(this.host.llvm(gives));
    const site = this.host.panicAt(span);
    this.host.emit(
      `${taken} = call i32 @fsh_rt_try_${lock ? "lock" : "write_lock"}(ptr ${at}, ptr ${site})`,
    );
    this.host.emit(`${poisoned} = icmp eq i32 ${taken}, 2`);
    new Lowering(this.host).panicIf(
      poisoned,
      "a task panicked while holding this lock, so the value it guards may be half changed",
      span,
    );
    this.host.emit(`${free} = icmp eq i32 ${taken}, 0`);
    this.host.emit(`br i1 ${free}, label %${run}, label %${busy}`);
    // The busy side comes first: it drops the callback's captures, which the call then takes.
    this.host.startBlock(busy);
    if (leftovers !== undefined) leftovers(this.host);
    const none =
      gives === "boolean"
        ? "false"
        : this.host.convert("zeroinitializer", "null", gives);
    this.host.emit(`store ${this.host.llvm(gives)} ${none}, ptr ${slot}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(run);
    this.host.emit(
      `${inside} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 1`,
    );
    const target = this.host.callOf(e.args[0]!)!;
    const chosen: string[] =
      this.host.bodyAt(target).params.length > 0 ? [`ptr ${inside}`] : [];
    const result = this.transfers().invoke(
      target,
      env,
      chosen,
      exprKey(e),
      new Hooks<H>(leftovers, undefined),
    );
    this.host.emit(`call void @fsh_rt_unlock(ptr ${at})`);
    const returns = this.host.inst(target).returns;
    const ran =
      gives === "boolean" ? "true" : this.host.convert(result!, returns, gives);
    this.host.emit(`store ${this.host.llvm(gives)} ${ran}, ptr ${slot}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    this.host.emit(`${got} = load ${this.host.llvm(gives)}, ptr ${slot}`);
    return this.transfers().chained(e, got, gives)!;
  }

  // A Cell's method: a plain load or store where it lives, which only one thread can reach.
  cellCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: InteriorType,
    at: string,
  ): string | undefined {
    const ty = this.host.llvm(this.host.tables.typing.rec(t).of);
    // Both are read before either is written, so a Cell swapped with itself keeps its value.
    if (callee.name === "swap") {
      const made = [
        this.host.value(e.args[0]!, false),
        this.host.temp(),
        this.host.temp(),
      ];
      const [other, mine, theirs] = made;
      this.host.emit(`${mine} = load ${ty}, ptr ${at}`);
      this.host.emit(`${theirs} = load ${ty}, ptr ${other}`);
      this.host.emit(`store ${ty} ${theirs}, ptr ${at}`);
      this.host.emit(`store ${ty} ${mine}, ptr ${other}`);
      return undefined;
    }
    // The argument runs first: it may use the same Cell.
    const given =
      callee.name === "get" ? undefined : this.transfers().owned(e.args[0]!);
    const old = this.host.temp();
    this.host.emit(`${old} = load ${ty}, ptr ${at}`);
    if (given === undefined)
      return this.host.copied(old, this.host.tables.typing.rec(t).of);
    this.host.emit(`store ${ty} ${given}, ptr ${at}`);
    if (callee.name === "replace") return old;
    this.host.dispose(old, this.host.tables.typing.rec(t).of);
    return undefined;
  }
}
