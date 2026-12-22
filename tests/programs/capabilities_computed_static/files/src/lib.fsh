const method = "static";

export function add(app: Mut<Router>): void {
  app[method]("/", ".");
}
