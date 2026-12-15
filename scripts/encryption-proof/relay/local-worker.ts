// workerd's local Durable Object namespace throws on jurisdiction(). Keep the EU
// selection mandatory here, then use its real SQLite-backed local namespace.
import worker, { CanvasRoom } from "../../../relay/src/index";

export { CanvasRoom };

export default {
  fetch(request: Request, env: Parameters<typeof worker.fetch>[1], ctx: ExecutionContext) {
    const ROOMS = new Proxy(env.ROOMS, {
      get(target, property, receiver) {
        if (property === "jurisdiction") {
          return (region: string) => {
            if (region !== "eu") throw Error("Expected the EU namespace");
            return target;
          };
        }
        return Reflect.get(target, property, receiver);
      },
    });
    return worker.fetch(request, { ...env, ROOMS }, ctx);
  },
};
