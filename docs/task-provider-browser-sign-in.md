# Browser sign-in for Tasks sources

Herm opens each provider’s official consent page in Chrome (or the default
browser if Chrome isn't installed). Chrome can reuse its signed-in session.
Herm doesn't access browser cookies. This is a separate OAuth grant, not an
export of the existing Hermes Connector connection.

## Deploy the sign-in service

1. Deploy `Scripts/task-oauth/broker.mjs` with Node.js 20 or newer behind a
   trusted HTTPS reverse proxy on a dedicated origin. The service listens only
   on loopback (`PORT` defaults to `8764`). Set `HERM_OAUTH_ORIGIN` to the public
   HTTPS origin without a path. Forward only the intended host, overwrite
   `X-Real-IP` with the verified client address, and don't log callback query
   strings, authorization headers, or request bodies. Apply normal edge rate
   limits. Use one service process or instance, since the five-minute pending
   sign-ins are held in memory.
2. Create the provider OAuth apps and register the exact HTTPS callbacks below.
   Store their client IDs and secrets in the service's environment or secret
   manager, never in the app bundle or source control. Omit a provider’s
   variables to leave its browser sign-in unavailable.

   | Provider | Callback path | Environment prefix | Permissions |
   | --- | --- | --- | --- |
   | [Jira Cloud](https://developer.atlassian.com/cloud/jira/platform/oauth-2-3lo-apps/) | `/v1/jira/callback` | `HERM_OAUTH_JIRA` | `read:jira-work`, `offline_access` |
   | [Asana](https://developers.asana.com/docs/oauth) | `/v1/asana/callback` | `HERM_OAUTH_ASANA` | `tasks:read`, `workspaces:read` |
   | [ClickUp](https://developer.clickup.com/docs/authentication) | `/v1/clickup/callback` | `HERM_OAUTH_CLICKUP` | Workspaces the user approves |
   | [GitLab.com](https://docs.gitlab.com/integration/oauth_provider/) | `/v1/gitlab/callback` | `HERM_OAUTH_GITLAB` | `read_api` |

   Append `_CLIENT_ID` and `_CLIENT_SECRET` to each prefix. Herm makes only read
   requests for task data, even if a provider grants wider access.
3. Set `HERM_OAUTH_REFRESH_KEY` to a base64-encoded random 32-byte key from the
   same secret manager. Keep it stable across restarts. Rotating it invalidates
   old refresh tickets and users will need to sign in again. Start the service
   with `node Scripts/task-oauth/broker.mjs`.
4. Set the nonsecret `HERM_TASK_OAUTH_BROKER_URL` repository variable for the
   release workflow, or pass it when running `Scripts/package-app.sh`. For a
   locally launched unconfigured binary, Herm also reads the same environment
   variable at runtime. Packaged builds have the HTTPS origin embedded; client
   secrets are never embedded. Without an origin, the API-token fallback
   continues to work.

## Verify

Run `node --test Scripts/task-oauth/broker.test.mjs`. These fixtures verify
consent URL construction, state and one-time completion, expiry and
cancellation, and provider-bound encrypted refresh tickets. After deployment,
complete one sign-in per provider with a test account and check that assigned
items appear in **Tasks → To plan**. **Disconnect** clears this Mac’s stored
credential. To revoke the OAuth grant itself, use the provider’s connected-app
settings.
