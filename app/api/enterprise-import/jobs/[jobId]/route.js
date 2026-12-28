import { handleGetEnterpriseImportJob } from "../../../../../lib/enterprise-import-jobs-api.mjs";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

export async function GET(request, { params }) {
  const { jobId } = await params;
  const result = await handleGetEnterpriseImportJob(request, jobId);
  return Response.json(result.body, {
    status: result.status,
    headers: result.headers
  });
}
