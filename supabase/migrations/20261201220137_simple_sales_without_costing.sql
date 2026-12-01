create or replace function public.owner_record_simple_sale(
  p_customer_id uuid, p_invoice_number text, p_job_number text, p_sale_date date,
  p_description text, p_quantity numeric, p_unit_price numeric, p_production_method text,
  p_material_notes text default null, p_due_date date default null,
  p_payment_number text default null, p_payment_method text default null,
  p_payment_amount numeric default 0, p_payment_reference text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_user uuid := auth.uid();
  v_business uuid;
  v_customer public.customers%rowtype;
  v_invoice uuid;
  v_job jsonb;
  v_job_id uuid;
  v_total numeric(14,2);
  v_paid numeric(14,2) := coalesce(p_payment_amount,0);
  v_sale_timestamp timestamptz;
  v_material_notes text := nullif(btrim(coalesce(p_material_notes,'')),'');
begin
  if v_user is null then raise exception 'Authentication required'; end if;
  select business_id into v_business from public.business_memberships
  where user_id=v_user and role='owner' order by created_at limit 1;
  if v_business is null then raise exception 'Owner workspace required'; end if;
  select * into v_customer from public.customers where id=p_customer_id and business_id=v_business;
  if not found then raise exception 'Customer does not belong to this business'; end if;
  if nullif(btrim(coalesce(p_invoice_number,'')),'') is null then raise exception 'Invoice number is required'; end if;
  if nullif(btrim(coalesce(p_job_number,'')),'') is null then raise exception 'Production job number is required'; end if;
  if p_sale_date is null then raise exception 'Sale date is required'; end if;
  if length(btrim(coalesce(p_description,'')))<2 then raise exception 'Sale description is required'; end if;
  if p_quantity is null or p_quantity<=0 or p_quantity<>trunc(p_quantity) then raise exception 'Quantity must be a whole number greater than zero'; end if;
  if p_unit_price is null or p_unit_price<=0 then raise exception 'Agreed unit price must be greater than zero'; end if;
  if p_production_method is null or p_production_method not in ('vinyl_cutting','dtf','screen_printing','sublimation','embroidery','other') then raise exception 'Unsupported production method'; end if;
  if length(coalesce(p_material_notes,''))>1200 then raise exception 'Material notes are too long'; end if;
  if v_paid<0 then raise exception 'Payment amount cannot be negative'; end if;
  v_total := round(p_quantity*p_unit_price,2);
  if v_paid>v_total then raise exception 'Payment cannot exceed the sale total'; end if;
  if v_paid>0 then
    if nullif(btrim(coalesce(p_payment_number,'')),'') is null then raise exception 'Payment number is required when money is received'; end if;
    if p_payment_method not in ('cash','mpesa_paybill') then raise exception 'Select a valid payment method'; end if;
    if p_payment_method='mpesa_paybill' and nullif(btrim(coalesce(p_payment_reference,'')),'') is null then raise exception 'M-Pesa Paybill reference is required'; end if;
  end if;
  v_sale_timestamp := p_sale_date::timestamp at time zone 'Africa/Nairobi';
  insert into public.sales_invoices(
    business_id,customer_id,quotation_id,invoice_number,status,issue_date,due_date,total,amount_paid,balance,created_by,created_at
  ) values (
    v_business,p_customer_id,null,btrim(p_invoice_number),
    case when v_paid=v_total then 'paid' when v_paid>0 then 'partially_paid' else 'sent' end,
    p_sale_date,p_due_date,v_total,v_paid,v_total-v_paid,v_user,v_sale_timestamp
  ) returning id into v_invoice;
  insert into public.sales_invoice_items(
    business_id,invoice_id,description,quantity,unit_price,line_total,direct_cost,cost_snapshot,item_type
  ) values (
    v_business,v_invoice,btrim(p_description),p_quantity,round(p_unit_price,2),v_total,0,
    jsonb_build_object('transaction_type','simple_sale','pricing_source','agreed_sale_price',
      'costing_status','not_recorded','costing_profile_id',null,'direct_cost_recorded',false,
      'production_method',p_production_method,'material_notes',v_material_notes,'sale_date',p_sale_date),
    'custom_production'
  );
  if v_paid>0 then
    insert into public.payments(business_id,customer_id,payment_number,method,amount,reference_code,received_at,received_by)
    values(v_business,p_customer_id,btrim(p_payment_number),p_payment_method,v_paid,
      nullif(btrim(p_payment_reference),''),v_sale_timestamp,v_user);
    insert into public.payment_allocations(business_id,payment_id,invoice_id,amount)
    select v_business,id,v_invoice,v_paid from public.payments
    where business_id=v_business and payment_number=btrim(p_payment_number);
  end if;
  v_job := public.owner_create_production_job_from_invoice(v_invoice,btrim(p_job_number),p_due_date);
  v_job_id := (v_job->>'job_id')::uuid;
  update public.production_jobs
  set notes=concat_ws(E'\n',nullif(notes,''),'Simple sale · costing not recorded at sale entry.',
      'Production method: '||replace(p_production_method,'_',' '),
      case when v_material_notes is null then null else 'Materials: '||v_material_notes end),
      created_at=v_sale_timestamp,actual_direct_cost=0
  where id=v_job_id and business_id=v_business;
  update public.audit_events
  set created_at=v_sale_timestamp,
      details=coalesce(details,'{}'::jsonb)||jsonb_build_object('sale_date',p_sale_date,
        'pricing_source','agreed_sale_price','costing_status','not_recorded',
        'production_method',p_production_method,'material_notes',v_material_notes)
  where business_id=v_business and entity_type='sales_invoice' and entity_id=v_invoice and event_type='quick_sale.created';
  insert into public.audit_events(business_id,actor_user_id,event_type,entity_type,entity_id,created_at,details)
  values(v_business,v_user,'simple_sale.created','sales_invoice',v_invoice,v_sale_timestamp,
    jsonb_build_object('job_id',v_job_id,'job_number',p_job_number,'sale_date',p_sale_date,
      'description',btrim(p_description),'quantity',p_quantity,'unit_price',round(p_unit_price,2),
      'total',v_total,'production_method',p_production_method,'material_notes',v_material_notes,
      'costing_status','not_recorded'));
  return jsonb_build_object('invoice_id',v_invoice,'invoice_number',p_invoice_number,
    'job_id',v_job_id,'job_number',p_job_number,'customer_name',v_customer.customer_name,
    'description',btrim(p_description),'quantity',p_quantity,'unit_price',round(p_unit_price,2),
    'total',v_total,'amount_paid',v_paid,'balance',v_total-v_paid,
    'payment_method',case when v_paid>0 then p_payment_method else null end,
    'payment_reference',case when v_paid>0 then nullif(btrim(p_payment_reference),'') else null end,
    'sale_date',p_sale_date,'costing_status','not_recorded',
    'production_method',p_production_method,'material_notes',v_material_notes);
end
$function$;
revoke all on function public.owner_record_simple_sale(uuid,text,text,date,text,numeric,numeric,text,text,date,text,text,numeric,text) from public;
grant execute on function public.owner_record_simple_sale(uuid,text,text,date,text,numeric,numeric,text,text,date,text,text,numeric,text) to authenticated;
