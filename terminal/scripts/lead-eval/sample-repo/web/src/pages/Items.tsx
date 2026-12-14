import { useEffect, useState } from "react";
import { api } from "../api";
import { ItemRow } from "../components/ItemRow";

export function Items() {
  const [items, setItems] = useState<any[]>([]);
  useEffect(() => { api<any[]>("/items").then(setItems); }, []);
  return <ul>{items.map((item) => <ItemRow key={item.id} item={item} />)}</ul>;
}
