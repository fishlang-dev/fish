const method = "get";

namespace Files {
  const method = "static";
  export interface Serves {
    [method](prefix: string, root: string, options?: StaticOptions): void;
  }
}

export function add(app: Mut<Files.Serves>): void {
  app.static("/", ".", null);
}

export const first = method;
