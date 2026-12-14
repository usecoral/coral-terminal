import { Link } from "react-router-dom";
import { fmtDate } from "../lib/format";

export function ItemRow({ item }: { item: any }) {
  return (
    <li>
      <Link to={`/items/${item.id}`}>{item.title}</Link> {item.dueAt && <span>due {fmtDate(item.dueAt)}</span>}
    </li>
  );
}
