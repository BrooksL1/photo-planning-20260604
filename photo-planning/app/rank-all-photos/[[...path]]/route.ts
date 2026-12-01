/** Public, read-only bridge to the separate Rank All Photos viewer on Brooks's Mac. */
export const dynamic = "force-dynamic";
const allowed = /^(?:|static\/(?:style\.css|app\.js|review\.html|review\.css|review\.js)|api\/(?:summary|photos|comparison|image\/[A-Za-z0-9-]{1,100}))$/;

export async function GET(request: Request, context: { params: Promise<{ path?: string[] }> }) {
  const path = (await context.params).path?.join("/") ?? "";
  if (!allowed.test(path)) return new Response("Not found", { status: 404 });
  const input = new URL(request.url);
  const origin = process.env.RANKALL_PUBLIC_ORIGIN;
  if (!origin) return new Response("The photo library is not connected right now.", { status: 503, headers: { "Cache-Control": "no-store" } });
  try {
    const root = new URL(origin);
    if (root.protocol !== "https:" || root.username || root.password || root.pathname !== "/" || root.search || root.hash) throw new Error("Invalid origin");
    const upstream = new URL("/" + path, root);
    if (path === "api/photos") upstream.search = input.search;
    const response = await fetch(upstream, { cache: "no-store", redirect: "error", headers: { "ngrok-skip-browser-warning": "1" }, signal: AbortSignal.timeout(15000) });
    const headers = new Headers();
    for (const name of ["content-type", "content-security-policy", "x-content-type-options", "referrer-policy"]) {
      const value = response.headers.get(name);
      if (value) headers.set(name, value);
    }
    headers.set("Cache-Control", "no-store");
    const body = !path && response.ok ? (await response.text()).replace("<head>", '<head><base href="/rank-all-photos/">') : response.body;
    return new Response(body, { status: response.status, headers });
  } catch {
    return new Response("The photo library is unavailable. The Mac may be offline.", { status: 503, headers: { "Cache-Control": "no-store" } });
  }
}
