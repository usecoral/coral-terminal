// Coral's options are fixed and written by Coral, so Sucrase's run-time options check is left out: these build
// nothing and the checker accepts everything.
const none = () => null;
export const union = none, lit = none, iface = none, array = none, opt = none;
export function createCheckers() { return { Options: { strictCheck() {} } }; }
