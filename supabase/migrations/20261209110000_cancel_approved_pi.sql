-- Redefine TASK-3235: Accounts can cancel a PI/Quotation that was approved but has no PO yet,
-- so it leaves "PO to issue". It goes back to the vendor as rejected, with the reason.

CREATE OR REPLACE FUNCTION public.guard_pi_stage()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.doc_stage IN ('proforma_invoice', 'quotation') THEN
      NEW.pi_approval_stage := 'awaiting_owner';
      NEW.pi_cycle := 1;
    ELSE
      NEW.pi_approval_stage := NULL;
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.pi_approval_stage IS DISTINCT FROM OLD.pi_approval_stage THEN
    IF current_setting('app.unified_rpc', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'A PI/Quotation moves between stages only through approval';
    END IF;
    IF NOT (
      OLD.pi_approval_stage IS NULL
      OR (OLD.pi_approval_stage = 'awaiting_owner' AND NEW.pi_approval_stage IN ('awaiting_accounts', 'rejected'))
      OR (OLD.pi_approval_stage = 'awaiting_accounts' AND NEW.pi_approval_stage IN ('approved', 'rejected'))
      OR (OLD.pi_approval_stage = 'rejected' AND NEW.pi_approval_stage = 'awaiting_owner')
      OR (OLD.pi_approval_stage = 'approved' AND NEW.pi_approval_stage = 'rejected' AND current_setting('app.pi_cancel', true) = '1')
    ) THEN
      RAISE EXCEPTION 'A PI/Quotation cannot move from % to %', OLD.pi_approval_stage, NEW.pi_approval_stage;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_approved_pi(p_id UUID, p_comment TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r public.vendor_invoices%ROWTYPE;
BEGIN
  SELECT * INTO r FROM public.vendor_invoices WHERE id = p_id FOR UPDATE;
  IF NOT FOUND OR r.doc_stage NOT IN ('proforma_invoice', 'quotation') THEN
    RAISE EXCEPTION 'PI/Quotation not found';
  END IF;
  IF NOT is_internal_staff(auth.uid()) OR get_user_tenant_id(auth.uid()) <> r.tenant_id THEN
    RAISE EXCEPTION 'Not authorised';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = auth.uid() AND role IN ('accounts', 'admin', 'platform_admin')) THEN
    RAISE EXCEPTION 'Only Accounts can cancel an approved PI/Quotation';
  END IF;
  IF r.pi_approval_stage IS DISTINCT FROM 'approved' THEN
    RAISE EXCEPTION 'Only an approved PI/Quotation can be cancelled here';
  END IF;
  IF EXISTS (SELECT 1 FROM public.purchase_orders WHERE pi_quotation_id = p_id OR invoice_id = p_id) THEN
    RAISE EXCEPTION 'A PO has already been issued for this PI/Quotation';
  END IF;
  IF trim(coalesce(p_comment, '')) = '' THEN
    RAISE EXCEPTION 'Add the reason so the vendor knows why it was cancelled';
  END IF;

  PERFORM set_config('app.unified_rpc', '1', true);
  PERFORM set_config('app.pi_cancel', '1', true);
  UPDATE public.vendor_invoices
     SET pi_approval_stage = 'rejected',
         status = 'rejected'::public.invoice_status,
         pi_status = 'rejected'::public.pi_quotation_status,
         pi_review_comments = 'Cancelled after approval: ' || trim(p_comment),
         pi_reviewed_by = auth.uid(),
         pi_reviewed_at = now(),
         pi_owner_approved_by = NULL,
         pi_owner_approved_at = NULL
   WHERE id = p_id;
  PERFORM set_config('app.pi_cancel', '', true);
END;
$$;

REVOKE ALL ON FUNCTION public.cancel_approved_pi(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_approved_pi(UUID, TEXT) TO authenticated;
