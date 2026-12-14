import { BrowserRouter, Route, Routes } from "react-router-dom";
import { Login } from "./pages/Login";
import { Items } from "./pages/Items";
import { ItemPage } from "./pages/ItemPage";
import { Nav } from "./components/Nav";

export function App() {
  return (
    <BrowserRouter>
      <Nav />
      <Routes>
        <Route path="/login" element={<Login />} />
        <Route path="/" element={<Items />} />
        <Route path="/items/:id" element={<ItemPage />} />
      </Routes>
    </BrowserRouter>
  );
}
