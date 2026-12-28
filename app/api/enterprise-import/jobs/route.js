import { handleCreateEnterpriseImportJob } from "../../../../lib/enterprise-import-jobs-api.mjs";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

export async function POST(request) {
  const result = await handleCreateEnterpriseImportJob(request);
  return Response.json(result.body, {
    status: result.status,
    headers: result.headers
  });
}
