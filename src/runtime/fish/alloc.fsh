// C-ABI entry points for the Fish allocator runtime unit, backing fsh_rt_alloc/fsh_rt_free
// when compiled with `--allocator=fish`. Exports only flat C-ABI functions.
import {
  fishAlloc,
  fishAllocPurge,
  fishAllocThreadExit,
  fishAllocThreadExitState,
  fishAllocThreadState,
  fishCalloc,
  fishFree,
  fishRealloc,
  fishUsableSize,
} from "./alloc_core.fsh";

export function fsh_fish_alloc(size: i64): MutPtr<u8> {
  return fishAlloc(size);
}

export function fsh_fish_calloc(count: i64, size: i64): MutPtr<u8> {
  return fishCalloc(count, size);
}

export function fsh_fish_realloc(ptr: MutPtr<u8>, size: i64): MutPtr<u8> {
  return fishRealloc(ptr, size);
}

export function fsh_fish_free(ptr: MutPtr<u8>): void {
  fishFree(ptr);
}

export function fsh_fish_usable_size(ptr: MutPtr<u8>): i64 {
  return fishUsableSize(ptr);
}

export function fsh_fish_alloc_purge(): void {
  fishAllocPurge();
}

export function fsh_fish_alloc_thread_exit(): void {
  fishAllocThreadExit();
}

export function fsh_fish_alloc_thread_state(): MutPtr<u8> {
  return fishAllocThreadState();
}

export function fsh_fish_alloc_thread_exit_state(state: MutPtr<u8>): void {
  fishAllocThreadExitState(state);
}
