import { useState } from "react";
import { api } from "../api";

export function Login() {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  async function submit() {
    const { token } = await api<{ token: string }>("/auth/login", { method: "POST", body: JSON.stringify({ email, password }) });
    localStorage.setItem("token", token);
    location.href = "/";
  }
  return (
    <form onSubmit={(e) => { e.preventDefault(); submit(); }}>
      <input value={email} onChange={(e) => setEmail(e.target.value)} placeholder="Email" />
      <input value={password} onChange={(e) => setPassword(e.target.value)} type="password" placeholder="Password" />
      <button type="submit">Sign in</button>
    </form>
  );
}
