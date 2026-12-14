import { useEffect, useState } from "react";
import { useParams } from "react-router-dom";
import { api } from "../api";
import { fmtDate } from "../lib/format";

export function ItemPage() {
  const { id } = useParams();
  const [item, setItem] = useState<any>(null);
  useEffect(() => { api<any>(`/items/${id}`).then(setItem); }, [id]);
  if (!item) return null;
  return (
    <article>
      <h1>{item.title}</h1>
      <p>Lent to {item.borrower ?? "nobody"}, due {fmtDate(item.dueAt)}</p>
      <p>Added {fmtDate(item.createdAt)}</p>
    </article>
  );
}
