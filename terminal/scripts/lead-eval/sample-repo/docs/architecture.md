# How Shelf fits together

The web app and the CLI both call the API. The API keeps everything in Postgres. Sign-in returns a token the
clients send as a Bearer header; `api/src/lib/auth.ts` reads it.
