-- Vendors could not send a second PI on a project for extra (overrun) amounts.
-- Their PIs carry no real number, so the document reader takes the heading "PI"
-- as the number, and every later PI on that project looked like a duplicate.
-- A PI now counts as a duplicate only when the number AND the amount match an
-- open or approved one on the same project; a PI for a different amount goes through.
CREATE OR REPLACE FUNCTION public.block_duplicate_pi()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.doc_stage IN ('proforma_invoice', 'quotation')
     AND NULLIF(trim(coalesce(NEW.pi_document_number, '')), '') IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(
      hashtext(NEW.vendor_id::text || '|' || coalesce(NEW.rmpl_project_id::text, '') || '|' || lower(trim(NEW.pi_document_number)))
    );
    IF EXISTS (
      SELECT 1 FROM public.vendor_invoices o
       WHERE o.vendor_id = NEW.vendor_id
         AND o.rmpl_project_id IS NOT DISTINCT FROM NEW.rmpl_project_id
         AND o.doc_stage IN ('proforma_invoice', 'quotation')
         AND lower(trim(o.pi_document_number)) = lower(trim(NEW.pi_document_number))
         AND o.pi_amount IS NOT DISTINCT FROM NEW.pi_amount
         AND o.status <> 'rejected'::public.invoice_status
    ) THEN
      RAISE EXCEPTION 'This PI/Quotation (%) has already been submitted for this project', NEW.pi_document_number;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
