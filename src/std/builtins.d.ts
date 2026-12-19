// Fish's built-in names as TypeScript sees them, which `fishc dts` puts first in the fish.d.ts it
// writes. Every number type is a plain `number`, so an `as` between them is a no-op, and a borrow
// is the value it borrows. The checker gives these their meaning; Fish never reads this file.
type i8 = number;
type i16 = number;
type i32 = number;
type i64 = number;
type i128 = number;
type isize = number;
type u8 = number;
type u16 = number;
type u32 = number;
type u64 = number;
type u128 = number;
type usize = number;
type f32 = number;
type f64 = number;
type Lifetime = unknown;
type Ref<T, L extends Lifetime = Lifetime> = T;
type Mut<T, L extends Lifetime = Lifetime> = T;
type Own<T> = T;
type Dyn<T> = T;
type Option<T> = T | null;
type Brand<T, Tag> = T & { readonly __brand?: Tag };
type Unit<T, U extends string> = T;
type FixedArray<T, N extends number = number> = T[];
type Ptr<T> = { readonly __ptr?: T };
type MutPtr<T> = { readonly __mutPtr?: T };
type JsValue = unknown;
// A shared value's fields read through it; it changes only inside `update`.
type shared<T> = T & { update<R>(f: (value: T) => R): R };
type Rc<T> = T & {
  update<R>(f: (value: T) => R): R;
  read<R>(f: (value: T) => R): R;
  downgrade(): Weak<T>;
};

interface Weak<T> {
  upgrade(): T | null;
}
interface Cell<T> {
  get(): T;
  set(value: T): void;
  replace(value: T): T;
  update(f: (value: T) => T): void;
  swap(other: Cell<T>): void;
}
interface CellConstructor {
  new <T>(value: T): Cell<T>;
}
declare var Cell: CellConstructor;
interface Atomic<T> {
  load(): T;
  store(value: T): void;
  add(n: T): T;
  sub(n: T): T;
  max(n: T): T;
  min(n: T): T;
  and(n: T): T;
  or(n: T): T;
  xor(n: T): T;
  exchange(value: T): T;
  compareExchange(expected: T, value: T): T;
}
interface AtomicConstructor {
  new <T>(value: T): Atomic<T>;
}
declare var Atomic: AtomicConstructor;
interface Lock<T> {
  update<R>(f: (value: T) => R): R;
  tryLock<R>(f: (value: T) => R): R | null;
}
interface LockConstructor {
  new <T>(value: T): Lock<T>;
}
declare var Lock: LockConstructor;
interface RwLock<T> {
  read<R>(f: (value: T) => R): R;
  update<R>(f: (value: T) => R): R;
  tryLock<R>(f: (value: T) => R): R | null;
}
interface RwLockConstructor {
  new <T>(value: T): RwLock<T>;
}
declare var RwLock: RwLockConstructor;
interface Permit {}
interface Semaphore {
  acquire(): Promise<Permit>;
  acquireMany(n: i64): Promise<Permit>;
  tryAcquire(): Permit | null;
  addPermits(n: i64): void;
  available(): i64;
}
interface SemaphoreConstructor {
  new (slots: i64): Semaphore;
}
declare var Semaphore: SemaphoreConstructor;
interface Channel<T> {
  send(value: T): Promise<void>;
  receive(): Promise<T | null>;
  trySend(value: T): boolean;
  tryReceive(): T | null;
  close(): void;
  clone(): Channel<T>;
}
interface ChannelConstructor {
  new <T>(capacity?: i64): Channel<T>;
}
declare var Channel: ChannelConstructor;
interface JoinHandle<T> extends PromiseLike<T> {
  join(): T;
  abort(): void;
  isFinished(): boolean;
}
interface TaskGroup {
  spawn<T>(task: Promise<T>): JoinHandle<T>;
  readonly signal: AbortSignal;
}
interface TaskGroupConstructor {
  new (): TaskGroup;
}
declare var TaskGroup: TaskGroupConstructor;

// Prints its arguments separated by spaces, as `console.log` does.
declare function print(...values: unknown[]): void;
declare function panic(message?: string): never;
declare function todo(message?: string): never;
declare function unreachable(message?: string): never;
declare function spawn<T>(task: Promise<T>): JoinHandle<T>;
declare function sleep(ms: i64, signal?: AbortSignal): Promise<void>;
declare function yieldNow(): Promise<void>;

// The runtime's sockets, whose methods the checker gives them.
interface TcpListener {}
interface TcpStream {}
interface UnixListener {}
interface UnixStream {}
interface UdpSocket {}

interface AbortSignal {
  readonly aborted: boolean;
  readonly reason: string | null;
  onabort: (() => void) | null;
  throwIfAborted(): void;
  addEventListener(type: "abort", listener: () => void): void;
}
interface AbortSignalConstructor {
  timeout(ms: i64): AbortSignal;
  any(signals: AbortSignal[]): AbortSignal;
  abort(reason?: string): AbortSignal;
}
declare var AbortSignal: AbortSignalConstructor;
interface AbortController {
  readonly signal: AbortSignal;
  abort(reason?: string): void;
}
interface AbortControllerConstructor {
  new (): AbortController;
}
declare var AbortController: AbortControllerConstructor;

// A Buffer is its bytes, with Node's methods the checker gives it.
type Buffer = u8[];
declare var Buffer: {
  from(value: string | u8[], encoding?: BufferEncoding): Buffer;
  alloc(size: i64, fill?: i64): Buffer;
  allocUnsafe(size: i64): Buffer;
  concat(list: Buffer[]): Buffer;
  byteLength(text: string): i64;
  compare(a: Buffer, b: Buffer): i64;
};
