#!/bin/bash
# Copies the public schema of one PostgreSQL database into another and proves the copy.
#
#   SRC_URL=postgres://... DST_URL=postgres://... scripts/pg-copy.sh [--yes] [--verify-only]
#
# The destination's public schema is replaced in one transaction: it ends up with the new copy
# or stays as it was. Ownership and grants are not carried over; everything belongs to the
# destination role, which must own its database. Extensions are not copied.
#
# The copy counts as good only if the source did not change during the run and the two sides
# then agree on every table (row count and a hash of the rows), sequence, column, index,
# constraint, enum, view, function and trigger. For a final cutover stop the application first:
# a write to the source while it is dumped makes the run fail before anything is replaced, and
# a write after that makes it fail with a destination that holds a copy already out of date.
#
#   --yes          do not ask before replacing the destination
#   --verify-only  compare the two databases and change nothing
#
# The source is read with pg_dump and plain queries only. The tools run in a container, so the
# machine needs Docker and nothing else; PG_COPY_IMAGE must be at least as new as both servers.
# TLS: the destination's certificate is verified against the public CAs, the source is required
# to use TLS without verification (managed databases often have a private CA); SRC_SSLMODE and
# DST_SSLMODE override that.
set -euo pipefail

image=${PG_COPY_IMAGE:-postgres:19-alpine}

if [ "${1:-}" != --inside ]; then
	yes=no
	mode=copy
	for arg in "$@"; do
		case $arg in
		--yes) yes=yes ;;
		--verify-only) mode=verify ;;
		*)
			awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0" >&2
			exit 2
			;;
		esac
	done
	: "${SRC_URL:?set SRC_URL to the connection URL of the source database}"
	: "${DST_URL:?set DST_URL to the connection URL of the destination database}"
	export SRC_URL DST_URL SRC_SSLMODE DST_SSLMODE
	self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
	inside() {
		docker run --rm -e SRC_URL -e DST_URL -e SRC_SSLMODE -e DST_SSLMODE \
			-v "$self:/pg-copy.sh:ro" "$image" bash /pg-copy.sh --inside "$@"
	}
	if [ "$mode" = verify ]; then
		inside verify
		exit
	fi
	inside describe
	if [ "$yes" != yes ]; then
		# the name is asked for, so that a swapped pair of URLs is noticed before anything is dropped
		dst=${DST_URL##*/}
		dst=${dst%%\?*}
		read -r -p "Type the destination database name to replace its public schema: " answer
		if [ "$answer" != "$dst" ]; then
			echo "pg-copy: not confirmed, nothing was changed" >&2
			exit 1
		fi
	fi
	inside copy
	exit
fi

# ---- from here on: inside the container ----

src() { PGSSLMODE=${SRC_SSLMODE:-require} "$@"; }
dst() {
	if [ -n "${DST_SSLMODE:-}" ]; then
		PGSSLMODE=$DST_SSLMODE "$@"
	else
		PGSSLMODE=verify-full PGSSLROOTCERT=system "$@"
	fi
}
query() { psql -X -A -t -q -v ON_ERROR_STOP=1 "$@"; }
# host:port/database of a URL, without the credentials
place() {
	local u=${1#*@}
	echo "${u%%\?*}"
}
fail() {
	echo "pg-copy: $*" >&2
	exit 1
}

# Everything the copy must preserve, as sorted text, one object per line. Objects that belong to
# an extension are left out: extensions are not copied.
snapshot_sql=$(
	cat <<'SQL'
-- everything that shapes how a value or a definition is printed, whatever the URL or the role sets
set client_encoding = 'UTF8';
set search_path = public;
set standard_conforming_strings = on;
set quote_all_identifiers = off;
set timezone = 'UTC';
set datestyle = 'ISO, YMD';
set intervalstyle = 'postgres';
set bytea_output = 'hex';
set extra_float_digits = 1;
set lc_monetary = 'C';
-- the relations of public that no extension owns; a subquery, so that nothing is created on the source
\set own '(select c.oid, c.relname, c.relkind from pg_class c where c.relnamespace = ''public''::regnamespace and not exists (select from pg_depend d where d.classid = ''pg_class''::regclass and d.objid = c.oid and d.deptype = ''e'')) own'
-- the row is spelled copied_row.*: a bare alias would mean a column of that name where one exists
select format(
	'select %L, count(*), coalesce(sum((%L || left(md5((copied_row.*)::text), 15))::bit(60)::bigint), 0) from public.%I copied_row',
	'table ' || relname, 'x', relname)
from :own where relkind in ('r', 'p') order by relname \gexec
-- read from the sequence itself: the catalogue view hides the position of one never called
select format('select %L, last_value, is_called from public.%I', 'sequence ' || relname, relname)
from :own where relkind = 'S' order by relname \gexec
select 'sequence-settings ' || s.sequencename,
	s.data_type, s.start_value, s.min_value, s.max_value, s.increment_by, s.cycle, s.cache_size
from pg_sequences s join :own on own.relname = s.sequencename and own.relkind = 'S'
where s.schemaname = 'public' order by 1;
select 'column ' || own.relname || '.' || a.attname, format_type(a.atttypid, a.atttypmod),
	case when a.attnotnull then 'not null' else 'null' end, coalesce(pg_get_expr(d.adbin, d.adrelid), '')
from pg_attribute a join :own on own.oid = a.attrelid and own.relkind in ('r', 'p')
	left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
where a.attnum > 0 and not a.attisdropped order by 1;
select 'index ' || i.indexname, i.indexdef
from pg_indexes i join :own on own.relname = i.indexname and own.relkind in ('i', 'I')
where i.schemaname = 'public' order by 1;
-- not-null constraints are catalogued only from PostgreSQL 18 on; the columns above carry them
select 'constraint ' || own.relname || '.' || c.conname, pg_get_constraintdef(c.oid)
from pg_constraint c join :own on own.oid = c.conrelid
where c.contype <> 'n' order by 1;
select 'enum ' || t.typname, string_agg(e.enumlabel, ',' order by e.enumsortorder)
from pg_type t join pg_enum e on e.enumtypid = t.oid
where t.typnamespace = 'public'::regnamespace group by 1 order by 1;
select 'view ' || own.relname, md5(pg_get_viewdef(own.oid))
from :own where own.relkind in ('v', 'm') order by 1;
select 'function ' || p.oid::regprocedure, md5(p.prosrc)
from pg_proc p
where p.pronamespace = 'public'::regnamespace
	and not exists (select from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
order by 1;
select 'trigger ' || own.relname || '.' || t.tgname, pg_get_triggerdef(t.oid)
from pg_trigger t join :own on own.oid = t.tgrelid
where not t.tgisinternal order by 1;
SQL
)
snapshot() { query "$@" <<<"$snapshot_sql"; }

summary_sql="select current_database() || ' on PostgreSQL ' || current_setting('server_version') || ', ' ||
	(select count(*) from pg_class where relnamespace = 'public'::regnamespace and relkind in ('r', 'p')) || ' tables in public, ' ||
	pg_size_pretty(pg_database_size(current_database()))"
major() { query -c "select current_setting('server_version_num')::int / 10000" "$1"; }
# which database a URL really leads to, however the URL spells it: the server's start time and
# the database's id, both as numbers, because text would follow the time zone and the encoding
# the URL or the role asks for
identity() { query -c "select extract(epoch from pg_postmaster_start_time()) || ' ' || oid from pg_database where datname = current_database()" "$1"; }

checks() {
	local tool src_id dst_id src_encoding dst_encoding
	src_id=$(src identity "$SRC_URL")
	dst_id=$(dst identity "$DST_URL")
	[ "$src_id" != "$dst_id" ] || fail "source and destination are the same database"
	tool=$(pg_dump --version | sed -E 's/.* ([0-9]+)\..*/\1/')
	src_major=$(src major "$SRC_URL")
	dst_major=$(dst major "$DST_URL")
	[ "$tool" -ge "$src_major" ] && [ "$tool" -ge "$dst_major" ] ||
		fail "the tools are version $tool, the servers $src_major and $dst_major: set PG_COPY_IMAGE to a newer image"
	[ "$dst_major" -ge "$src_major" ] || fail "the destination ($dst_major) is older than the source ($src_major)"
	src_encoding=$(src query -c 'show server_encoding' "$SRC_URL")
	dst_encoding=$(dst query -c 'show server_encoding' "$DST_URL")
	[ "$src_encoding" = "$dst_encoding" ] || fail "source and destination use different encodings"
}

compare() { # compare SOURCE_SNAPSHOT DESTINATION_SNAPSHOT
	if ! diff -U 0 <(echo "$1") <(echo "$2") >/tmp/diff; then
		echo "pg-copy: the two sides differ (- source, + destination):" >&2
		cat /tmp/diff >&2
		exit 1
	fi
	echo "$2" | awk -F'|' 'sub(/^table /, "") { printf "  %-28s %10s rows\n", $1, $2 }'
	echo "$2" | awk '/^table / { t++; next } /^sequence / { s++; next } /^sequence-settings / { next } { o++ }
		END { printf "pg-copy: %d tables, %d sequences and %d other objects are identical on both sides\n", t, s, o }'
}

case ${2:-} in
describe)
	checks
	echo "source:      $(place "$SRC_URL"): $(src query -c "$summary_sql" "$SRC_URL")"
	echo "destination: $(place "$DST_URL"): $(dst query -c "$summary_sql" "$DST_URL")"
	;;
verify)
	checks
	# assigned first: a snapshot that failed must stop the run, not be compared
	source_now=$(src snapshot "$SRC_URL")
	destination_now=$(dst snapshot "$DST_URL")
	compare "$source_now" "$destination_now"
	;;
copy)
	checks
	# a swapped pair of URLs would otherwise empty the production database
	[ "$(dst query -c "select count(*) from pg_namespace where nspname in ('heroku_ext', '_heroku')" "$DST_URL")" = 0 ] ||
		fail "the destination is a Heroku Postgres database; refusing to replace it"
	[ "$(dst query -c "select pg_get_userbyid(datdba) = current_user from pg_database where datname = current_database()" "$DST_URL")" = t ] ||
		fail "the destination role does not own its database"

	before=$(src snapshot "$SRC_URL")
	src pg_dump --format=custom --schema=public --no-owner --no-acl --file=/tmp/copy.dump "$SRC_URL"
	after=$(src snapshot "$SRC_URL")
	if [ "$before" != "$after" ]; then
		diff -U 0 <(echo "$before") <(echo "$after") >&2 || true
		fail "the source changed while it was dumped (see above); stop the application and run again. Nothing was replaced"
	fi

	# the whole script is written out first: a restore that died half-way must not be committed
	pg_restore --list /tmp/copy.dump >/tmp/copy.toc
	{
		echo 'set client_min_messages = warning;'
		echo 'drop schema if exists public cascade;'
		# whether the archive creates the schema itself depends on the pg_dump version and the source
		grep -q -E '^[0-9]+; [0-9]+ [0-9]+ SCHEMA - public ' /tmp/copy.toc || echo 'create schema public;'
		pg_restore --no-owner --no-acl --file=- /tmp/copy.dump
	} >/tmp/copy.sql
	dst psql -X -q -v ON_ERROR_STOP=1 --single-transaction --file=/tmp/copy.sql "$DST_URL" >/dev/null
	# shared catalogues are not the role's to analyse; only that warning is silenced
	dst query -c 'set client_min_messages = error' -c 'analyze' "$DST_URL"

	foreign=$(
		dst query "$DST_URL" <<'SQL'
select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relowner <> current_user::regrole
union all select t.typname from pg_type t where t.typnamespace = 'public'::regnamespace and t.typowner <> current_user::regrole
union all select p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proowner <> current_user::regrole
union all select nspname from pg_namespace where nspname = 'public' and nspowner <> current_user::regrole
SQL
	)
	[ -z "$foreign" ] || fail "objects in the destination not owned by its role: $foreign"

	# the source is read last, so that it is watched for as long as the run reads anything
	copied=$(dst snapshot "$DST_URL")
	final=$(src snapshot "$SRC_URL")
	if [ "$after" != "$final" ]; then
		diff -U 0 <(echo "$after") <(echo "$final") >&2 || true
		fail "the source changed after it was dumped (see above): the destination now holds a copy that is already out of date. Stop the application and run again"
	fi
	compare "$after" "$copied"
	echo "pg-copy: owner of everything in public: $(dst query -c 'select current_user' "$DST_URL"); extensions: $(dst query -c "select string_agg(extname, ', ' order by extname) from pg_extension" "$DST_URL")"
	;;
*)
	fail "unknown step"
	;;
esac
