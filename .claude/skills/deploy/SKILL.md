---
name: deploy
description: Deploy Sense to the Raspberry Pi, check a deploy, or roll one back. Use when asked to deploy, ship or release this app.
---

# Deploy Sense

**Pushing to `main` deploys.** `.github/workflows/publish.yml` runs the tests, builds the
arm64 image and pushes it to Docker Hub as `mrkaye97/sense:latest` and `sha-<commit>`.
Every minute the Pi compares `latest` with what it's running, and pulls it if it changed
(`../me/pi/crons/scripts/pull_deploy.sh`). Pushes that only touch Markdown don't deploy.

On the Pi, the service, database and secrets are still named `sure`.

## 1. Before pushing

- Look for new files in `priv/repo/migrations` since the last deploy. If there are any,
  follow "With migrations" below first.
- Syncs run at 00:00, 06:00, 12:00 and 18:00 UTC, with a follow-up 5 minutes later.
  Don't let a deploy land during one.
- Being asked to deploy doesn't cover committing. Ask before committing anything.

## 2. Check

Follow the build with `gh run watch`. The Pi picks the image up within a minute or two
of it finishing. On the Pi, in `~/me/pi`:

```sh
sudo docker compose ps sure-web                  # just created, and (healthy)
sudo docker compose logs --since 5m sure-web     # no [error]
tail /srv/pi/status/deploy/deploy.log            # says why, if nothing happened
```

Then check that the public `/sign-in` page returns 200. The domain is `APP_DOMAIN` in
`../me/pi/sure/.env`.

## With migrations

The container runs migrations when it starts, before the app. They only go up, so the
way back is a backup. Do this **before pushing to `main`**.

1. **Rehearse on the Pi, on a copy of the live database.** Build the commit from a clean
   export and push it under a tag the Pi doesn't watch:

   ```sh
   DIR=$(mktemp -d) && git archive HEAD | tar -x -C "$DIR"
   docker build --platform linux/arm64 -t mrkaye97/sense:rehearsal "$DIR"
   docker push mrkaye97/sense:rehearsal
   ```

   Create `sure_rehearsal` owned by `sure`, and fill it with
   `pg_dump -U postgres -Fc sure | pg_restore -U postgres -d sure_rehearsal`. Put the
   rehearsal image in an override file, then run only the migration:

   ```sh
   sudo docker compose -f compose.yaml -f new.yaml run --rm --no-deps -T \
     -e POSTGRES_DB=sure_rehearsal sure-web bin/sense eval Sense.Release.migrate
   ```

   Compare counts and totals before and after. Don't start the app itself on the copy:
   it would sync with Plaid and move the banks' positions.
2. **Back up**, right before pushing:

   ```sh
   umask 077
   sudo docker compose exec -T postgres pg_dump -U postgres -Fc sure > ~/sure-before-<commit>.dump
   ```

   Copy it to `~/sure-backups` on the Mac and compare checksums before going on.
3. After the deploy, check that every new version is in `ecto_schema_migrations`, repeat
   the comparison on the live database, and drop `sure_rehearsal`.

## Roll back

- **Without migrations:** revert the commit on `main` and push. To skip the build, set the
  `sure-web` image in `../me/pi/compose.yaml` to `mrkaye97/sense:sha-<commit>`, then commit
  (signed, or the Pi refuses it) and push. Later pushes to Sense don't deploy until it's
  back on `latest`.
- **With migrations:** the old app can't read the new schema. Pin the previous image as
  above, with `sure-web` stopped and the backup restored first. Restoring loses everything
  since the backup, so ask first.

## Watch out for

- `ssh pi` uses the home network. Elsewhere, go through Tailscale: pass the Pi's address
  from `tailscale status` as `-o HostName=…`, and keep host key checking on.
- `docker` on the Pi needs `sudo`.
- `docker compose exec` and `run` read stdin, and swallow the rest of a script that's
  piped to `ssh`. Copy the script over and run it with `</dev/null`.
- Never print the values in `/srv/pi/secrets/sure.env`, or real financial data.
- `SECRET_KEY_BASE` encrypts the bank tokens. If it changes, every bank has to be added
  again.
- This repo is public. Keep addresses, domains and secrets out of it.
