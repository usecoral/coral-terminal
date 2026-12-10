// What `mods check` and `mods shot` draw with. Coral runs nothing for them; live data replaces this.

const H = 3600000;
const T0 = Date.parse("2026-11-15T12:00:00Z");
const iso = (h: number) => new Date(T0 - h * H).toISOString();

function pr(o: any) {
  const ok = o.ok ?? 40;
  const bad = o.bad ?? 0;
  const run = o.run ?? 0;
  return {
    id: `PR_${o.number}`,
    number: o.number,
    title: o.title,
    url: `https://github.com/${o.repo ?? "acme/app"}/pull/${o.number}`,
    isDraft: !!o.draft,
    createdAt: iso(o.age ?? 30),
    updatedAt: iso(o.upd ?? 2),
    additions: o.add ?? 120,
    deletions: o.del ?? 30,
    changedFiles: 6,
    headRefName: o.head ?? `feat-${o.number}`,
    headRefOid: "a1b2c3d4e5f6a7b8c9d0a1b2c3d4e5f6a7b8c9d0",
    baseRefName: o.base ?? "main",
    mergeStateStatus: o.ms ?? "CLEAN",
    mergeable: o.mergeable ?? "MERGEABLE",
    reviewDecision: o.decision ?? "APPROVED",
    repository: { nameWithOwner: o.repo ?? "acme/app", mergeQueue: o.queue === false ? null : { id: "MQ_1" } },
    author: { login: o.author ?? "you" },
    labels: { nodes: [] },
    latestOpinionatedReviews: { nodes: (o.reviews ?? [["APPROVED", "sam"]]).map(([state, login]: string[]) => ({ state, author: { login } })) },
    reviewThreads: {
      nodes: Array.from({ length: o.threads ?? 0 }, (_, i) => ({
        id: `T_${o.number}_${i}`,
        isResolved: false,
        path: "src/app.ts",
        line: 12 + i,
        comments: { totalCount: 1, nodes: [{ author: { login: "sam" }, body: "Could this be a constant?", createdAt: iso(3), pullRequestReview: { id: "R_1" } }] },
      })),
    },
    mergeQueueEntry: o.mq ?? null,
    timelineItems: { nodes: [{ createdAt: iso(o.req ?? 5) }] },
    commits: {
      nodes: [
        {
          commit: {
            statusCheckRollup: {
              state: bad ? "FAILURE" : run ? "PENDING" : "SUCCESS",
              contexts: {
                totalCount: ok + bad + run,
                checkRunCountsByState: [
                  { state: "SUCCESS", count: ok },
                  { state: "FAILURE", count: bad },
                  { state: "IN_PROGRESS", count: run },
                ],
                statusContextCountsByState: o.visual ? [{ state: "PENDING", count: 1 }] : [],
                nodes: [
                  ...Array.from({ length: bad }, (_, i) => ({ __typename: "CheckRun", name: `test (${i + 1}/9)`, status: "COMPLETED", conclusion: "FAILURE" })),
                  ...(o.visual ? [{ __typename: "StatusContext", context: "storybook/chromatic", state: "PENDING", description: "3 changes must be accepted", targetUrl: "https://www.chromatic.com/build" }] : []),
                ],
              },
            },
          },
        },
      ],
    },
  };
}

export const SAMPLE_MINE = {
  data: {
    viewer: { login: "you" },
    search: {
      issueCount: 7,
      nodes: [
        pr({ number: 4127, title: "fix(api): retry webhook deliveries on 502", bad: 2, ok: 50, decision: "REVIEW_REQUIRED", reviews: [], age: 20 }),
        pr({ number: 4119, title: "feat: billing page shows usage by project", threads: 2, decision: "CHANGES_REQUESTED", reviews: [["CHANGES_REQUESTED", "kim"]], age: 50 }),
        pr({ number: 4102, title: "chore(ci): split the e2e job into shards", age: 70 }),
        pr({ number: 4131, title: "feat(ui): new onboarding checklist", visual: true, age: 6 }),
        pr({ number: 4090, title: "refactor: move auth helpers to their own module", mq: { position: 2, state: "QUEUED", enqueuedAt: iso(0.4) }, age: 90 }),
        pr({ number: 4140, title: "feat(db): add events table", head: "events-1", age: 10, ok: 30, run: 12, decision: "REVIEW_REQUIRED", reviews: [] }),
        pr({ number: 4141, title: "feat(db): write events from the API", head: "events-2", base: "events-1", age: 9 }),
        pr({ number: 4142, title: "feat(ui): events timeline", head: "events-3", base: "events-2", draft: true, age: 8, decision: "REVIEW_REQUIRED", reviews: [] }),
        pr({ number: 4088, title: "docs: explain the deploy checklist", decision: "REVIEW_REQUIRED", reviews: [], age: 120, repo: "acme/docs", queue: false }),
      ],
    },
  },
};

export const SAMPLE_REVIEW = {
  data: {
    viewer: { login: "you" },
    direct: {
      nodes: [
        pr({ number: 4133, title: "fix: typo in invite email", add: 3, del: 3, author: "kim", decision: "REVIEW_REQUIRED", reviews: [], req: 2 }),
        pr({ number: 4098, title: "feat(search): rank by recency", add: 410, del: 90, author: "lee", decision: "REVIEW_REQUIRED", reviews: [["APPROVED", "sam"]], req: 40 }),
      ],
    },
    team: {
      nodes: [
        pr({ number: 4133, title: "fix: typo in invite email", add: 3, del: 3, author: "kim", decision: "REVIEW_REQUIRED", reviews: [], req: 2 }),
        pr({ number: 4077, title: "perf: cache the project list", add: 220, del: 40, author: "ana", decision: "REVIEW_REQUIRED", reviews: [], req: 30 }),
      ],
    },
  },
};
