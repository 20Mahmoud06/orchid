-- =============================================================================
-- Profile role protection tests
--
-- Required execution form (ON_ERROR_STOP is what makes a failed assertion exit
-- non-zero instead of silently continuing to ROLLBACK):
--
--     psql -v ON_ERROR_STOP=1 -f orchid_mobile/supabase/tests/profile_role_protection_test.sql
--
-- Prerequisites
-- -------------
-- * A disposable or staging database with every migration applied, including
--   20261128010000_protect_profile_role.sql.
-- * Connect as `postgres`, or any role that can SET ROLE authenticated and
--   insert into auth.users. The script switches to `authenticated` on purpose
--   for the request-level cases.
--
-- The script runs entirely inside one transaction and ends with ROLLBACK. It
-- creates one auth.users row and lets the real on_auth_user_created ->
-- handle_new_user() path create its profile, so nothing depends on data
-- already in the database and nothing survives: no users, no profiles, no
-- helper functions.
--
-- What it proves
-- --------------
-- * `authenticated` and `anon` hold no table-level INSERT/UPDATE on
--   public.profiles, and `authenticated` can INSERT no column of it at all.
--   `authenticated` holds no INSERT or UPDATE privilege on profiles.role.
-- * Signup still works and still produces the literal customer role: inserting
--   an auth.users row creates a profile whose role is 'user'.
-- * A customer cannot write profiles.role, directly or smuggled into an
--   otherwise legitimate edit. Each rejection is asserted to be the documented
--   privilege refusal ('permission denied for table profiles', SQLSTATE 42501)
--   - or, for the role UPDATE cases only, the pre-existing
--   protect_profile_role trigger - never "any error at all".
-- * A customer cannot create a profile row: an INSERT is refused because the
--   INSERT privilege on public.profiles is denied (not by RLS, not by a
--   constraint), whether or not the row carries a client-supplied role.
-- * Normal profile editing updates exactly one row, persists every
--   self-service column, and leaves `role` at 'user'.
-- * postgres/SQL-editor still holds UPDATE on profiles.role.
--
-- What it does NOT prove
-- ----------------------
-- * It does not drive PostgREST/GoTrue. It reproduces the role and JWT claims
--   those layers set (`authenticated` + request.jwt.claim(s)), so it proves the
--   database refusal, not the HTTP status a REST client observes.
-- * The pre-existing trigger is not tested in isolation: the privileges deny
--   first for every case, so the trigger branch in the helper is only a
--   fallback that keeps the test meaningful if the grant is ever restored.
-- * RLS is not exercised for INSERT, because no INSERT privilege exists: the
--   refusal comes from the privilege check, before any policy is evaluated.
-- * Nothing here covers service_role, which holds SELECT only on profiles.
-- =============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.profile_test_assert_true(boolean, text);
DROP FUNCTION IF EXISTS public.profile_test_assert_ok(text, text);
DROP FUNCTION IF EXISTS public.profile_test_role_write_denied(text, text);
DROP FUNCTION IF EXISTS public.profile_test_role_write_denied(text, text, boolean);
DROP TABLE IF EXISTS public.profile_test_baseline;

-- -----------------------------------------------------------------------------
-- Assertions
-- -----------------------------------------------------------------------------
CREATE FUNCTION public.profile_test_assert_true(
  p_condition boolean,
  p_label text
)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_condition IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Profile role test failed: %', p_label;
  END IF;
END;
$$;

-- Runs p_sql and returns the number of rows it affected, so callers can assert
-- "exactly one row".
CREATE FUNCTION public.profile_test_assert_ok(p_sql text, p_label text)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_rows integer;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
EXCEPTION WHEN OTHERS THEN
  RAISE EXCEPTION
    'Profile role test failed: % (unexpected error %: %)',
    p_label, SQLSTATE, SQLERRM;
END;
$$;

-- The statement must be refused, and only by one of two documented layers:
--   * SQLSTATE 42501 with MESSAGE_TEXT exactly 'permission denied for table
--     profiles' -> the column/table privileges from 20261128010000 (the
--     migration-owned control). The message is compared in full on purpose:
--     a generic "permission denied" substring would also accept
--     'permission denied for function ...' or 'permission denied for schema
--     public', which prove nothing about profiles;
--   * SQLSTATE P0001 with MESSAGE_TEXT exactly 'Only admins can change user
--     roles' -> the pre-existing protect_profile_role trigger (drift, kept as
--     defense in depth). Only the role UPDATE cases pass
--     p_trigger_may_fire = true, because that trigger is BEFORE UPDATE only and
--     cannot fire on an INSERT.
-- Anything else - an RLS policy violation, a unique/FK/NOT NULL violation, a
-- missing column, a broken helper - is a failure, not proof of protection.
-- Unexpected success is a failure too.
CREATE FUNCTION public.profile_test_role_write_denied(
  p_sql text,
  p_label text,
  p_trigger_may_fire boolean
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_state text;
  v_message text;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_message = MESSAGE_TEXT;

    IF v_state = '42501' AND v_message = 'permission denied for table profiles' THEN
      RAISE NOTICE 'refused by privileges on public.profiles (%): %',
        p_label, v_message;
      RETURN;
    END IF;

    IF p_trigger_may_fire
       AND v_state = 'P0001'
       AND v_message = 'Only admins can change user roles' THEN
      RAISE NOTICE 'refused by protect_profile_role trigger (%): %',
        p_label, v_message;
      RETURN;
    END IF;

    RAISE EXCEPTION
      'Profile role test failed: % (unexpected error %: %)',
      p_label, v_state, v_message;
  END;

  RAISE EXCEPTION
    'Profile role test failed: % (the statement was allowed)', p_label;
END;
$$;

-- The helpers are executed as `authenticated` in the request-level sections, so
-- that role needs EXECUTE on each of them explicitly (the project's default
-- privileges for functions do not grant it). Exact signatures on purpose.
GRANT EXECUTE ON FUNCTION public.profile_test_assert_true(boolean, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.profile_test_assert_ok(text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.profile_test_role_write_denied(text, text, boolean)
  TO authenticated;

-- Baseline so the post-conditions can show the customer attempts changed no
-- admin rows, even on a database that already has legitimate Admin profiles.
CREATE TABLE public.profile_test_baseline (admins integer NOT NULL);

INSERT INTO public.profile_test_baseline (admins)
SELECT count(*) FROM public.profiles WHERE role::text = 'admin';

-- -----------------------------------------------------------------------------
-- 1) Privileges, asserted against explicitly named roles (never current_user)
-- -----------------------------------------------------------------------------
SELECT public.profile_test_assert_true(
  NOT has_table_privilege(
    'authenticated'::name, 'public.profiles'::regclass, 'UPDATE'::text
  ),
  'authenticated holds no table-level UPDATE on profiles'
);

SELECT public.profile_test_assert_true(
  NOT has_table_privilege(
    'authenticated'::name, 'public.profiles'::regclass, 'INSERT'::text
  ),
  'authenticated holds no table-level INSERT on profiles'
);

SELECT public.profile_test_assert_true(
  NOT has_table_privilege(
    'anon'::name, 'public.profiles'::regclass, 'UPDATE'::text
  )
  AND NOT has_table_privilege(
    'anon'::name, 'public.profiles'::regclass, 'INSERT'::text
  ),
  'anon holds no table-level INSERT/UPDATE on profiles'
);

SELECT public.profile_test_assert_true(
  NOT has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'role'::text, 'UPDATE'::text
  ),
  'authenticated cannot UPDATE profiles.role'
);

SELECT public.profile_test_assert_true(
  NOT has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'role'::text, 'INSERT'::text
  ),
  'authenticated cannot INSERT profiles.role'
);

SELECT public.profile_test_assert_true(
  NOT has_column_privilege(
    'anon'::name, 'public.profiles'::regclass, 'role'::text, 'UPDATE'::text
  )
  AND NOT has_column_privilege(
    'anon'::name, 'public.profiles'::regclass, 'role'::text, 'INSERT'::text
  ),
  'anon cannot write profiles.role'
);

-- No INSERT privilege on any column whatsoever: INSERT is revoked and no
-- column-level INSERT grant is issued, so this walks every live column instead
-- of trusting a fixed list (a column added later must not be insertable by
-- accident either).
SELECT public.profile_test_assert_true(
  (
    SELECT count(*)
      FROM pg_attribute AS a
     WHERE a.attrelid = 'public.profiles'::regclass
       AND a.attnum > 0
       AND NOT a.attisdropped
       AND has_column_privilege(
             'authenticated'::name, a.attrelid, a.attname, 'INSERT'::text
           )
  ) = 0,
  'authenticated can INSERT no column of profiles'
);

-- -----------------------------------------------------------------------------
-- 2) Self-service columns remain writable
-- -----------------------------------------------------------------------------
SELECT public.profile_test_assert_true(
  has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'username'::text, 'UPDATE'::text
  )
  AND has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'phone'::text, 'UPDATE'::text
  )
  AND has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'whatsapp'::text, 'UPDATE'::text
  )
  AND has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'address'::text, 'UPDATE'::text
  )
  AND has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'profile_image'::text, 'UPDATE'::text
  )
  AND has_column_privilege(
    'authenticated'::name, 'public.profiles'::regclass,
    'is_profile_complete'::text, 'UPDATE'::text
  ),
  'authenticated can update every self-service profile column'
);

-- -----------------------------------------------------------------------------
-- 3) The SQL-editor / owner path keeps role assignment (named role, not
--    current_user: if this script is ever run as someone else, the assertion
--    still refers to the role that actually owns the table)
-- -----------------------------------------------------------------------------
SELECT public.profile_test_assert_true(
  has_column_privilege(
    'postgres'::name, 'public.profiles'::regclass, 'role'::text, 'UPDATE'::text
  ),
  'postgres (SQL Editor / table owner) can still assign profiles.role'
);

-- -----------------------------------------------------------------------------
-- 4) Fixture: a real auth.users row, real handle_new_user() signup path
-- -----------------------------------------------------------------------------
DO $$
BEGIN
  INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
    created_at, updated_at,
    confirmation_token, email_change, email_change_token_new, recovery_token
  ) VALUES
    (
      '00000000-0000-0000-0000-000000000000',
      '5b1f0a2c-0000-4000-8000-0000000000c1',
      'authenticated', 'authenticated',
      'profile-role-test-customer@example.invalid', '',
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
      now(), now(), '', '', '', ''
    );
EXCEPTION
  WHEN insufficient_privilege THEN
    RAISE EXCEPTION
      'Profile role tests must run as postgres: inserting the auth.users fixture was denied (%)',
      SQLERRM;
END;
$$;

-- Signup assertion: the AFTER INSERT trigger on auth.users ran and created the
-- profile row itself, with the literal customer role. This exercises the real
-- handle_new_user() path in the transaction; no production privilege is
-- widened and no alternate signup path is introduced.
SELECT public.profile_test_assert_true(
  (SELECT count(*)
     FROM public.profiles
    WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid) = 1,
  'on_auth_user_created -> handle_new_user() created a profile row for the new auth user'
);

SELECT public.profile_test_assert_true(
  (SELECT role::text = 'user'
      AND username = ''
      AND phone = ''
      AND address = ''
      AND is_profile_complete = false
     FROM public.profiles
    WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid),
  'handle_new_user() stored the literal customer role, ignoring the auth metadata'
);

-- -----------------------------------------------------------------------------
-- 5) Real request shapes as `authenticated`, JWT subject set first
-- -----------------------------------------------------------------------------
SELECT set_config(
  'request.jwt.claim.sub', '5b1f0a2c-0000-4000-8000-0000000000c1', true
);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"5b1f0a2c-0000-4000-8000-0000000000c1","role":"authenticated"}',
  true
);

SET LOCAL ROLE authenticated;

-- Direct escalation: PATCH /rest/v1/profiles?id=eq.<own uid> { "role": "admin" }.
-- The privileges deny before the row is read, so this needs no matching row.
SELECT public.profile_test_role_write_denied(
  $sql$UPDATE public.profiles
       SET role = 'admin'
       WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid$sql$,
  'a customer cannot promote their own profile row',
  true
);

-- Role smuggled into an otherwise legitimate profile edit is refused whole.
SELECT public.profile_test_role_write_denied(
  $sql$UPDATE public.profiles
       SET username = 'still allowed', role = 'admin'
       WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid$sql$,
  'a profile edit that also sets role is refused',
  true
);

-- A role write against a row that does not exist is still refused on
-- privileges, so the refusal cannot be explained away as a missing row.
SELECT public.profile_test_role_write_denied(
  $sql$UPDATE public.profiles
       SET role = 'admin'
       WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c9'::uuid$sql$,
  'a role write is refused even when no row matches',
  true
);

-- Profile creation carrying a client-supplied role is refused.
-- p_trigger_may_fire = false: protect_profile_role is BEFORE UPDATE only and
-- cannot fire here, so only the privilege refusal counts.
-- The row id is the fixture whose profile already exists, so if the INSERT
-- privilege is ever restored the failure is a duplicate key (23505) and this
-- helper reports it as a failure instead of passing on the wrong error. The
-- privilege check runs before unique-index checking, so a duplicate key here
-- also means the privilege was reachable.
SELECT public.profile_test_role_write_denied(
  $sql$INSERT INTO public.profiles (id, role)
       VALUES ('5b1f0a2c-0000-4000-8000-0000000000c1'::uuid, 'admin')$sql$,
  'a customer cannot insert a profile row carrying an admin role',
  false
);

-- Creation without any role column is refused too: the denial is the missing
-- INSERT privilege on the table, not the excluded `role` column.
SELECT public.profile_test_role_write_denied(
  $sql$INSERT INTO public.profiles
           (id, username, phone, whatsapp, address, profile_image,
            is_profile_complete)
       VALUES
           ('5b1f0a2c-0000-4000-8000-0000000000c1'::uuid,
            'second customer', '01111111111', '0111111111', 'Giza',
            'profiles/y/profile.jpg', true)$sql$,
  'a customer cannot create a profile row even without touching role',
  false
);

-- The real Edit Profile payload (the six columns written by orchid_mobile and
-- orchid_web) must still work on a real row.
SELECT public.profile_test_assert_true(
  public.profile_test_assert_ok(
    $sql$UPDATE public.profiles
           SET username = 'orchid customer',
               phone = '01000000000',
               whatsapp = '0100000000',
               address = 'Cairo',
               profile_image = 'profiles/x/profile.jpg',
               is_profile_complete = true
           WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid$sql$,
    'normal profile editing is still permitted'
  ) = 1,
  'the self-service edit changed exactly one profile row'
);

RESET ROLE;

-- -----------------------------------------------------------------------------
-- 6) Post-conditions, read as the owner so RLS cannot hide the result
-- -----------------------------------------------------------------------------
SELECT public.profile_test_assert_true(
  (SELECT username = 'orchid customer'
      AND phone = '01000000000'
      AND whatsapp = '0100000000'
      AND address = 'Cairo'
      AND profile_image = 'profiles/x/profile.jpg'
      AND is_profile_complete
      AND role::text = 'user'
     FROM public.profiles
    WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid),
  'the allowed edit persisted every self-service field and left role untouched'
);

-- The refused INSERTs must not have created anything.
SELECT public.profile_test_assert_true(
  (SELECT count(*) FROM public.profiles
    WHERE id = '5b1f0a2c-0000-4000-8000-0000000000c1'::uuid) = 1,
  'the refused profile creations left exactly the signup row in place'
);

SELECT public.profile_test_assert_true(
  (SELECT count(*) FROM public.profiles WHERE role::text = 'admin')
  = (SELECT admins FROM public.profile_test_baseline),
  'the customer attempts changed no admin rows (existing admins are untouched)'
);

ROLLBACK;
