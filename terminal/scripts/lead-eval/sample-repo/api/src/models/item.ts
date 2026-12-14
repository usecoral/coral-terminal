export interface Item {
  id: string;
  ownerId: string;
  title: string;
  borrower: string | null;
  dueAt: string | null;
  createdAt: string;
}
