// expect: o1 2 pen
// expect: error: expected an integer from 1 to 10 at $.items[0].qty
import { Item, Order } from "./schemas.fsh";

function first(o: Ref<Order>): Item {
  return o.items[0]!.clone();
}

function main() {
  try {
    const o = Order.parse(`{"id": "o1", "items": [{"name": "pen", "qty": 2}]}`);
    console.log(o.id, o.items[0]!.qty, first(o).name);
    Order.parse(`{"id": "o2", "items": [{"name": "ink", "qty": 0}]}`);
  } catch (e) {
    console.log("error:", e.message);
  }
}
