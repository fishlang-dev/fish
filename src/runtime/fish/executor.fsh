// Flat C-ABI entry points for the pure-Fish work-stealing executor and sync runtime unit,
// compiled as a standalone runtime object (`--lib --runtime-unit-obj --emit-obj`) when
// selected via `--runtime-unit executor=fish`.
import {
  rtDequeFree,
  rtDequeLen,
  rtDequeNew,
  rtDequePop,
  rtDequePush,
  rtDequeSteal,
  rtExecComplete,
  rtExecInit,
  rtExecNext,
  rtExecPending,
  rtExecShutdown,
  rtExecSpawn,
  rtExecSteals,
  rtMutexFree,
  rtMutexLock,
  rtMutexNew,
  rtMutexTryLock,
  rtMutexUnlock,
  rtSemAcquire,
  rtSemAvailable,
  rtSemFree,
  rtSemNew,
  rtSemRelease,
  rtSemTryAcquire,
} from "./executor_core.fsh";

export function fsh_fish_deque_new(capacity: i64): i64 {
  return rtDequeNew(capacity);
}

export function fsh_fish_deque_push(handle: i64, item: i64): i32 {
  return rtDequePush(handle, item);
}

export function fsh_fish_deque_pop(handle: i64, outItem: MutPtr<i64>): i32 {
  return rtDequePop(handle, outItem);
}

export function fsh_fish_deque_steal(handle: i64, outItem: MutPtr<i64>): i32 {
  return rtDequeSteal(handle, outItem);
}

export function fsh_fish_deque_len(handle: i64): i64 {
  return rtDequeLen(handle);
}

export function fsh_fish_deque_free(handle: i64): void {
  rtDequeFree(handle);
}

export function fsh_fish_exec_init(numWorkers: i64, queueCap: i64): i32 {
  return rtExecInit(numWorkers, queueCap);
}

export function fsh_fish_exec_spawn(taskId: i64, workerHint: i64): i32 {
  return rtExecSpawn(taskId, workerHint);
}

export function fsh_fish_exec_next(
  workerId: i64,
  outTaskId: MutPtr<i64>,
): i32 {
  return rtExecNext(workerId, outTaskId);
}

export function fsh_fish_exec_complete(): void {
  rtExecComplete();
}

export function fsh_fish_exec_pending(): i64 {
  return rtExecPending();
}

export function fsh_fish_exec_steals(): i64 {
  return rtExecSteals();
}

export function fsh_fish_exec_shutdown(): void {
  rtExecShutdown();
}

export function fsh_fish_mutex_new(): i64 {
  return rtMutexNew();
}

export function fsh_fish_mutex_try_lock(handle: i64): i32 {
  return rtMutexTryLock(handle);
}

export function fsh_fish_mutex_lock(handle: i64): i32 {
  return rtMutexLock(handle);
}

export function fsh_fish_mutex_unlock(handle: i64): i32 {
  return rtMutexUnlock(handle);
}

export function fsh_fish_mutex_free(handle: i64): void {
  rtMutexFree(handle);
}

export function fsh_fish_sem_new(initialPermits: i64): i64 {
  return rtSemNew(initialPermits);
}

export function fsh_fish_sem_try_acquire(handle: i64, count: i64): i32 {
  return rtSemTryAcquire(handle, count);
}

export function fsh_fish_sem_acquire(handle: i64, count: i64): i32 {
  return rtSemAcquire(handle, count);
}

export function fsh_fish_sem_release(handle: i64, count: i64): i32 {
  return rtSemRelease(handle, count);
}

export function fsh_fish_sem_available(handle: i64): i64 {
  return rtSemAvailable(handle);
}

export function fsh_fish_sem_free(handle: i64): void {
  rtSemFree(handle);
}
