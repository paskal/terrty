#!/bin/bash
# One login role and one database of the same name for every APP_PASSWORD_<name> variable, with
# the variable's value as the role's password. The role owns its database and nothing else:
# pg_hba.conf lets a role into the database that carries its name only.
#
# Runs by itself when the data directory is first initialised. To add a database later, or to
# change a password, edit the env file, recreate the container and run it again:
#   docker compose up -d ksinia-pg
#   docker exec -u postgres ksinia-pg /docker-entrypoint-initdb.d/app-databases.sh
set -euo pipefail

for var in $(compgen -v APP_PASSWORD_ || true); do
	name=${var#APP_PASSWORD_}
	if [[ ! $name =~ ^[a-z][a-z0-9_]{0,62}$ ]]; then
		echo "app-databases: $var: the name must be lower-case letters, digits and underscores, 63 at most" >&2
		exit 1
	fi
	if [ -z "${!var}" ]; then
		echo "app-databases: $var is empty" >&2
		exit 1
	fi
	# the password travels in the environment, so it never appears in a command line
	APP_ROLE_PASSWORD="${!var}" psql -X -q -v ON_ERROR_STOP=1 --username postgres --dbname postgres -v name="$name" <<'SQL'
\getenv password APP_ROLE_PASSWORD
SELECT format('CREATE ROLE %I LOGIN', :'name')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'name') \gexec
ALTER ROLE :"name" PASSWORD :'password';
SELECT format('CREATE DATABASE %I OWNER %I', :'name', :'name')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'name') \gexec
REVOKE ALL ON DATABASE :"name" FROM PUBLIC;
SQL
	echo "app-databases: role and database $name are in place"
done
