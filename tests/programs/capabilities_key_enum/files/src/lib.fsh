enum Name {
  Files = "static",
}

interface Serves {
  [Name.Files](prefix: string, root: string, options?: StaticOptions): void;
}

export function add(app: Mut<Serves>): void {
  app.static("/", ".", null);
}
