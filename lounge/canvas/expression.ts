export function evaluate(tree: any, env: any): any {
  const [op, x, y] = tree;
  const visit = (item: any) => evaluate(item, env);
  const get = (obj: any, k: string) =>
    obj && Object.hasOwn(obj, k) ? obj[k] : null;
  switch (op) {
    case "name":
      return get(env, x);
    case "get":
      return get(visit(x), y);
    case "value":
      return x;
    case "list":
      return x.map(visit);
    case "and":
      return x.every(visit);
    case "or":
      return x.some(visit);
    case "not":
      return !visit(x);
  }
  const a = visit(x),
    b = visit(y);
  if (op === "eq") return a === b;
  if (op === "noteq") return a !== b;
  if (op === "in")
    return Array.isArray(b)
      ? b.includes(a)
      : typeof b === "string" && typeof a === "string" && b.includes(a);
  if (typeof a !== typeof b || !["string", "number"].includes(typeof a))
    return false;
  switch (op) {
    case "gt":
      return a > b;
    case "gte":
      return a >= b;
    case "lt":
      return a < b;
    case "lte":
      return a <= b;
    default:
      throw Error("invalid condition");
  }
}
