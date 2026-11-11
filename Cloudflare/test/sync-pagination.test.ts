import { describe, expect, it } from "vitest";
import { routeWorker } from "../src/router";
import { descriptor, guide, request, seedOwner, workerEnv } from "./support";

type Page = {
  guides: { guide: { id: string }; revision: number; photos: unknown[] }[];
  tombstones: { id: string; revision: number }[];
  nextCursor: number;
  hasMore: boolean;
};

async function seedGuide(owner: string, id: string, state = "active"): Promise<void> {
  const photo = await descriptor();
  await workerEnv.DB.batch([
    workerEnv.DB.prepare("INSERT INTO sync_guides VALUES (?, ?, ?, 1, ?, 1, 1, 1)")
      .bind(owner, id, state, JSON.stringify(guide(id))),
    workerEnv.DB.prepare("INSERT INTO sync_guide_photos VALUES (?, ?, 0, ?, ?, 3, 2, ?)")
      .bind(owner, id, photo.sha256, photo.byteCount, `test/${owner}/${id}`)
  ]);
}

async function page(after = 0, limit = 50, token = "token-a"): Promise<Page> {
  const response = await routeWorker(request(`/v1/sync/snapshot?after=${after}&limit=${limit}`, token), workerEnv);
  expect(response.status, await response.clone().text()).toBe(200);
  return response.json();
}

describe("incremental sync pages", () => {
  it("bounds pages, batches photo manifests, and isolates owners", async () => {
    await seedOwner("owner-a", "token-a");
    await seedOwner("owner-b", "token-b");
    for (let index = 0; index < 53; index++) await seedGuide("owner-a", `guide-${index}`);
    await seedGuide("owner-b", "foreign");
    await seedGuide("owner-a", "pending", "pending");
    const first = await page();
    expect(first.guides).toHaveLength(50);
    expect(first.guides.every((entry) => entry.photos.length === 1)).toBe(true);
    expect(first.hasMore).toBe(true);
    const second = await page(first.nextCursor);
    expect(second.guides).toHaveLength(3);
    expect(second.hasMore).toBe(false);
    expect(new Set([...first.guides, ...second.guides].map((entry) => entry.guide.id)).size).toBe(53);
    expect(await page(second.nextCursor)).toEqual({ guides: [], tombstones: [], nextCursor: second.nextCursor, hasMore: false });
    expect((await page(0, 50, "token-b")).guides.map((entry) => entry.guide.id)).toEqual(["foreign"]);
  });

  it("moves repeated updates forward without growing the log and carries deletions", async () => {
    await seedOwner("owner-a", "token-a");
    await seedGuide("owner-a", "first");
    await seedGuide("owner-a", "second");
    const initial = await page(0, 1);
    expect(initial.guides[0].guide.id).toBe("first");
    for (let index = 0; index < 3; index++) {
      await workerEnv.DB.prepare("UPDATE sync_guides SET revision = revision + 1 WHERE id = 'first'").run();
    }
    const next = await page(initial.nextCursor);
    expect(next.guides.find((entry) => entry.guide.id === "first")?.revision).toBe(4);
    expect(await workerEnv.DB.prepare("SELECT COUNT(*) AS count FROM sync_changes").first("count")).toBe(2);
    await workerEnv.DB.batch([
      workerEnv.DB.prepare("INSERT INTO sync_tombstones VALUES ('owner-a', 'first', 5, 1, 2)"),
      workerEnv.DB.prepare("DELETE FROM sync_guides WHERE id = 'first'")
    ]);
    const deleted = await page(next.nextCursor);
    expect(deleted.guides).toEqual([]);
    expect(deleted.tombstones).toEqual([{ id: "first", revision: 5, deletedAt: 2 }]);
    expect(deleted.nextCursor).toBeGreaterThan(next.nextCursor);
  });

  it("tracks activation but not unfinished uploads and preserves legacy responses", async () => {
    await seedOwner("owner-a", "token-a");
    await seedGuide("owner-a", "pending", "pending");
    expect((await page()).guides).toEqual([]);
    await workerEnv.DB.prepare("UPDATE sync_guides SET state = 'active' WHERE id = 'pending'").run();
    expect((await page()).guides).toHaveLength(1);
    const legacy = await routeWorker(request("/v1/sync/snapshot", "token-a"), workerEnv);
    expect(await legacy.json()).toMatchObject({ guides: [{ guide: { id: "pending" }, photos: [{}] }], tombstones: [] });
  });

  it.each(["after=-1", "after=1.5", "after=9007199254740992", "limit=0", "limit=51", "limit=abc"])("rejects invalid parameters: %s", async (query) => {
    await seedOwner("owner-a", "token-a");
    const response = await routeWorker(request(`/v1/sync/snapshot?${query}`, "token-a"), workerEnv);
    expect(response.status).toBe(400);
  });
});
