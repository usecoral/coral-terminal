// Source maps are never asked for: Sucrase keeps every line where it was.
const no = () => { throw new Error("source maps are not built in"); };
export const GenMapping = no, maybeAddSegment = no, toEncodedMap = no;
