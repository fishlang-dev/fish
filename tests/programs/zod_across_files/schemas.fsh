import { z } from "zod";

export const Item = z.object({ name: z.string().min(1), qty: z.number().int().min(1).max(10) });
export type Item = z.infer<typeof Item>;
export const Order = z.object({ id: z.string(), items: z.array(Item) });
export type Order = z.infer<typeof Order>;
