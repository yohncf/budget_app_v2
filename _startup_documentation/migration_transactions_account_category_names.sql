-- ============================================================================
-- Supabase SQL Migration Script: transactions account_name & category_name
-- Project: budget_app_v2
-- ============================================================================

-- 1. Add account_name and category_name columns if they do not exist
ALTER TABLE public.transactions
    ADD COLUMN IF NOT EXISTS account_name TEXT,
    ADD COLUMN IF NOT EXISTS category_name TEXT;

-- 2. Backfill existing transactions from accounts and categories
UPDATE public.transactions AS t
SET
    account_name = a.name,
    category_name = c.name
FROM public.accounts AS a, public.categories AS c
WHERE t.account_id = a.id
  AND t.category_id = c.id;

-- 3. Enforce NOT NULL now that all existing rows are populated
ALTER TABLE public.transactions
    ALTER COLUMN account_name SET NOT NULL,
    ALTER COLUMN category_name SET NOT NULL;

-- 4. Automatically populate/sync account_name and category_name on insert/update
CREATE OR REPLACE FUNCTION public.sync_transaction_names()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'INSERT' OR NEW.account_id IS DISTINCT FROM OLD.account_id OR NEW.account_name IS NULL THEN
        SELECT a.name INTO NEW.account_name
        FROM public.accounts AS a
        WHERE a.id = NEW.account_id;
    END IF;

    IF TG_OP = 'INSERT' OR NEW.category_id IS DISTINCT FROM OLD.category_id OR NEW.category_name IS NULL THEN
        SELECT c.name INTO NEW.category_name
        FROM public.categories AS c
        WHERE c.id = NEW.category_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_sync_transaction_names
BEFORE INSERT OR UPDATE ON public.transactions
FOR EACH ROW
EXECUTE FUNCTION public.sync_transaction_names();

-- 5. Propagate account renames to transactions
CREATE OR REPLACE FUNCTION public.propagate_account_name_to_transactions()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF NEW.name IS DISTINCT FROM OLD.name THEN
        UPDATE public.transactions
        SET account_name = NEW.name
        WHERE account_id = NEW.id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_propagate_account_name_to_transactions
AFTER UPDATE OF name ON public.accounts
FOR EACH ROW
EXECUTE FUNCTION public.propagate_account_name_to_transactions();

-- 6. Propagate category renames to transactions
CREATE OR REPLACE FUNCTION public.propagate_category_name_to_transactions()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF NEW.name IS DISTINCT FROM OLD.name THEN
        UPDATE public.transactions
        SET category_name = NEW.name
        WHERE category_id = NEW.id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_propagate_category_name_to_transactions
AFTER UPDATE OF name ON public.categories
FOR EACH ROW
EXECUTE FUNCTION public.propagate_category_name_to_transactions();

-- 7. Reload PostgREST schema cache
NOTIFY pgrst, 'reload schema';

-- Verify table schema
SELECT column_name, data_type, is_nullable
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'transactions'
ORDER BY ordinal_position;
