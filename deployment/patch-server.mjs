import fs from "node:fs";

// Public registration is disabled on this provisioned deployment.
const authPath = "/app/deeptutor/api/routers/auth.py";
const auth = fs.readFileSync(authPath, "utf8");
const startMarker = '@router.post("/register", status_code=status.HTTP_201_CREATED)';
const endMarker = '@router.get("/is_first_user")';
const start = auth.indexOf(startMarker);
const end = auth.indexOf(endMarker, start);
if (start < 0 || end <= start || auth.split(startMarker).length !== 2) {
  throw new Error("Unexpected registration endpoint");
}
const registration = `${startMarker}
async def register(body: RegisterRequest, request: Request, response: Response) -> dict:
    """Public self-registration is disabled for this deployment."""
    raise HTTPException(
        status_code=status.HTTP_403_FORBIDDEN,
        detail="Self-registration is disabled. Contact the administrator.",
    )


`;
fs.writeFileSync(authPath, auth.slice(0, start) + registration + auth.slice(end));

const promptPath = "/app/deeptutor/visualizers/builtin.py";
const source = fs.readFileSync(promptPath, "utf8");
const oldPrompt = "SetPointSize, SetLabelVisible and SetLabelMode sparingly";
if (source.split(oldPrompt).length !== 2) {
  throw new Error("Unexpected GeoGebra prompt");
}
fs.writeFileSync(promptPath, source.replace(oldPrompt, "SetPointSize, ShowLabel and SetLabelMode sparingly"));
