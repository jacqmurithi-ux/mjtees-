create or replace function public.owner_operational_report()
returns jsonb language plpgsql stable set search_path to 'public', 'pg_temp'
as $function$
declare v_business uuid; v_result jsonb; v_sales numeric(14,2); v_cost numeric(14,2);
        v_uncosted_sales numeric(14,2); v_uncosted_count integer;
begin
  select business_id into v_business from public.business_memberships
  where user_id=auth.uid() and role='owner' limit 1;
  if v_business is null then raise exception 'Owner workspace required'; end if;
  select coalesce(sum(i.total),0) into v_sales from public.sales_invoices i
  where i.business_id=v_business and i.status not in('draft','void');
  select coalesce(sum(ii.direct_cost),0) into v_cost
  from public.sales_invoice_items ii join public.sales_invoices i on i.id=ii.invoice_id
  where ii.business_id=v_business and i.status not in('draft','void')
    and coalesce(ii.cost_snapshot->>'costing_status','recorded')<>'not_recorded';
  select coalesce(sum(i.total),0),count(*) into v_uncosted_sales,v_uncosted_count
  from public.sales_invoices i
  where i.business_id=v_business and i.status not in('draft','void')
    and exists(select 1 from public.sales_invoice_items ii where ii.invoice_id=i.id
      and ii.business_id=i.business_id and ii.cost_snapshot->>'costing_status'='not_recorded');
  select jsonb_build_object(
    'invoiced_sales',v_sales,'direct_production_cost',v_cost,
    'gross_profit',case when v_uncosted_count>0 then null else v_sales-v_cost end,
    'gross_margin_percent',case when v_uncosted_count>0 then null when v_sales>0 then round(((v_sales-v_cost)/v_sales)*100,2) else null end,
    'costing_incomplete_sales',v_uncosted_sales,'costing_incomplete_invoice_count',v_uncosted_count,
    'payments_received',coalesce((select sum(amount) from public.payments where business_id=v_business),0),
    'outstanding_receivables',coalesce((select sum(balance) from public.sales_invoices where business_id=v_business and status not in('draft','void')),0),
    'active_jobs',(select count(*) from public.production_jobs where business_id=v_business and stage not in('delivered','cancelled')),
    'delivered_jobs',(select count(*) from public.production_jobs where business_id=v_business and stage='delivered'),
    'average_turnaround_hours',(select round(avg(extract(epoch from (delivered_at-created_at))/3600)::numeric,2) from public.production_jobs where business_id=v_business and delivered_at is not null),
    'stock_items',(select count(*) from public.stock_items where business_id=v_business and active),
    'low_stock_items',(select count(*) from public.stock_items where business_id=v_business and active and quantity_on_hand<=reorder_level),
    'expenses',coalesce((select sum(amount) from public.expenses where business_id=v_business),0),
    'cash_received',coalesce((select sum(amount) from public.payments where business_id=v_business and method='cash'),0),
    'mpesa_received',coalesce((select sum(amount) from public.payments where business_id=v_business and method='mpesa_paybill'),0)
  ) into v_result;
  return v_result;
end
$function$;
