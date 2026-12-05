# Private campaign attachments

This patch adds PDF attachments to campaign delivery and preview emails. The
editor saves attachments separately from campaign content. Scheduled and sent
campaigns show a read-only list; unschedule a campaign before changing its files.
Cloning copies both metadata and file contents to independent storage keys.
Deleting individual campaigns or project-selected campaigns removes their files.

Attachments are not part of `Keila.Files`, the public campaign view, the archive,
or the REST API. Form, double-opt-in, welcome and transactional messages without
a campaign ID remain unchanged. No download endpoint is added.

## Storage and limits

Set `ATTACHMENTS_DIR` to a dedicated private directory writable by the application.
Never place it inside `USER_CONTENT_DIR`, `priv/static`, an Apache DocumentRoot,
or any other directory served over HTTP. Development and test use a temporary
directory by default. In production, attachment uploads fail if this variable
is missing; campaigns without attachments continue to work.

Files use UUID filenames, directory permissions `0700` and file permissions
`0600`. Cleaned original filenames, content type, size, SHA-256 and ordering
are stored in `mailings_campaign_attachments`. Delivery reads and verifies all
attachments before invoking the mail adapter. A missing or changed file fails
the message and logs `attachment_unavailable`; no incomplete email is sent.
Preview delivery also checks all files before starting any recipient's task.

Limits can be overridden in application configuration:

```elixir
config :keila, Keila.Mailings.Attachments,
  allowed_types: ["application/pdf"],
  max_file_size: 5_000_000,
  max_total_size: 10_000_000,
  max_count: 5
```

Sizes are decimal bytes (5 MB = 5,000,000 bytes), before MIME/base64 encoding.
Only PDF is implemented, checked using both the extension and `%PDF-` magic.
Changing `allowed_types` does not add support for another format. This check is
not a full PDF parser or malware scanner. Use positive limits.

Campaign row locks serialize attachment changes against scheduling and sending.
Database rollback compensates file creations and staged removals. A filesystem
and a database cannot share an atomic commit: a machine/process crash can still
leave an orphan UUID file or a `.deleted-UUID` staging file. Keep database and
attachment backups together; investigate such files against database records
before removing them. The file journal covers normal errors and exceptions, not
power loss. Direct SQL/cascade deletion outside the campaign deletion functions
does not run file cleanup.

## Isolated development

Use a separate Compose project and database outside the production directory.
The upstream build environment is `elixir:1.20-otp-29-alpine`. Install build
dependencies only in that container. Do not mount production configuration,
database data or upload directories into the test environment.

```sh
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix format --check-formatted
MIX_ENV=test mix test
```

The feature tests use temporary private directories and `Swoosh.Adapters.Test`.
They do not send SMTP mail. LiveView tests give each simulated upload a separate
transport so consuming one file does not close another file's test channel.

## Production deployment (requires operator approval)

Complete development and obtain approval before building the production image
or modifying `/opt/keila`.

1. From the reviewed feature checkout, build:

   ```sh
   docker build -f ops/Dockerfile -t keila-lichtamstein:0.40.2-attachments .
   ```

2. In `/opt/keila`, back up `docker-compose.yml` and `.env` into a root-only,
   dated backup directory. Never print `.env`. Before changing the running
   service, create and verify a database backup:

   ```sh
   umask 077
   mkdir -p /opt/keila/backups
   docker compose exec -T postgres pg_dump -U keila -d keila -Fc \
     > /opt/keila/backups/keila-before-attachments-$(date +%Y%m%d-%H%M%S).dump
   ```

   Verify the command succeeded and the dump can be listed with `pg_restore -l`.
   If attachments already exist, back up their directory as well.

3. Create `/opt/keila/data/attachments` with mode `0700` and ownership matching
   the container's effective UID. Confirm that UID from the built image/Compose
   configuration; do not make the directory world-writable.

4. Update only the Keila service's image, environment and additional volume:

   ```yaml
   services:
     keila:
       image: keila-lichtamstein:0.40.2-attachments
       # Keep the existing env_file, uploads volume and other settings.
       ports:
         - "127.0.0.1:4000:4000"
       volumes:
         - ./data/uploads:/uploads
         - ./data/attachments:/attachments
   ```

   Add `ATTACHMENTS_DIR=/attachments` to the root-owned, mode-600 `.env`.
   Leave PostgreSQL and all other services unchanged. Validate Compose using
   `docker compose config --quiet`, which does not print interpolated secrets.

5. Run `docker compose up -d --no-deps keila`. Release startup runs the migration
   automatically via `Keila.ReleaseTasks.init/0`. Inspect logs with secrets
   redacted; do not print the generated root password or environment. Check
   local/public login, the loopback-only port binding, container state, and an
   existing Logenarchiv page. Apache needs no change for this patch.

6. With the operator's approved recipient, send a preview with two PDFs and a
   small real campaign. Check received filenames, PDF contents and MIME types;
   check cloning and deleting the test campaign. SMTP message size includes
   base64 overhead, so a 10 MB attachment total produces a larger message.

## Rollback

Pause campaign sending first. Change only the Keila service image back to
`pentacent/keila:0.40.2`, then run `docker compose up -d --no-deps keila`.
Keep the private attachment volume and database table for a later return to the
patch. The additional table does not interfere with the original version;
do not roll back the database migration or delete files as part of image rollback.

The original image does not know about attachments and would send queued or newly
started campaigns without them. Before rollback, ensure no attachment-bearing
campaign is queued, scheduled or in progress; otherwise stop sending and resolve
those jobs first. A database restore is a separate recovery decision because it
would overwrite changes made after the backup.
