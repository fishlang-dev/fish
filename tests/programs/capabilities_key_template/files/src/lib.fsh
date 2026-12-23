const start = "stat";

interface Serves {
  [`${start}ic`](prefix: string, root: string, options?: StaticOptions): void;
}

export function add(app: Mut<Serves>): void {
  app.static("/", ".", null);
}
