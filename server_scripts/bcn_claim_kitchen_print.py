# API Server Script — Allow Guest OFF
user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Authentication is required.")
if user != "Administrator" and not frappe.db.exists("Has Role", {"parent": user, "parenttype": "User", "role": "BCN Printer Client"}):
    frappe.throw("BCN Printer Client role is required.")
company = frappe.db.get_value("POS Profile", "DMT", "company")
if not company:
    frappe.throw("POS Profile DMT company is required.")
claim_doctype = "BCN Kitchen Print Claim"
if not frappe.db.exists("DocType", claim_doctype):
    frappe.throw("Missing BCN Kitchen Print Claim DocType.")
if frappe.request.method != "POST":
    frappe.throw("POST required.")
so = (frappe.form_dict.get("sales_order") or "").strip()
printer = (frappe.form_dict.get("printer_name") or "").strip()
if not so or not printer:
    frappe.throw("Sales Order and Printer are required.")
visible = frappe.get_list("Sales Order", filters={"name": so, "company": company}, fields=["name", "customer"], page_length=1)
if not visible:
    frappe.throw("Sales Order not accessible.")
customer = visible[0].customer
frappe.db.sql("SELECT name FROM `tabCustomer` WHERE name=%(customer)s FOR UPDATE", {"customer": customer})
orders = frappe.db.sql("SELECT name, customer, owner, creation, custom_last_ordered_by, custom_last_ordered_at, remarks, company, docstatus, custom_restaurant_status FROM `tabSales Order` WHERE name=%(so)s FOR UPDATE", {"so": so}, as_dict=True)
if not orders or orders[0].company != company or orders[0].customer != customer:
    frappe.throw("Sales Order changed or not accessible.")
order = orders[0]
frappe.response["message"] = {"protocol_version": 2, "job": None}
active = frappe.db.sql("SELECT name FROM `tabBCN Kitchen Print Claim` WHERE sales_order=%(so)s AND status='Processing' FOR UPDATE", {"so": so}, as_dict=True)
if not active and order.docstatus == 0 and order.custom_restaurant_status == "Open":
    printer_configs = {}
    for counter in frappe.get_all("Kitchen Counter", fields=["name", "custom_printer_name", "custom_printer_ip", "custom_bluetooth_mac_address"], limit_page_length=0):
        p = (counter.custom_printer_name or "").strip()
        if p and ((counter.custom_printer_ip or "").strip() or (counter.custom_bluetooth_mac_address or "").strip()):
            printer_configs[counter.name] = p
    group_counter_map = {}
    for group in frappe.get_all("Item Group", fields=["name", "custom_oc_counter"], limit_page_length=0):
        group_counter_map[group.name] = (group.custom_oc_counter or "").strip()
    rows = frappe.db.sql("SELECT name, item_code, item_name, qty, custom_printed_qty, uom, custom_kitchen_note, custom_foc, custom_parcel FROM `tabSales Order Item` WHERE parent=%(so)s AND parenttype='Sales Order' AND parentfield='items' ORDER BY idx FOR UPDATE", {"so": so}, as_dict=True)
    groups = {}
    for row in rows:
        pending = frappe.utils.flt(row.qty) - frappe.utils.flt(row.custom_printed_qty)
        if pending <= 0:
            continue
        group = frappe.db.get_value("Item", row.item_code, "item_group")
        printer = printer_configs.get(group_counter_map.get(group))
        if not printer:
            continue
        if printer not in groups:
            groups[printer] = []
        groups[printer].append({
            "row_name": row.name, "item_code": row.item_code,
            "item_name": row.item_name or row.item_code,
            "qty": pending, "uom": row.uom or "",
            "kitchen_note": row.custom_kitchen_note or "",
            "custom_foc": 1 if row.custom_foc else 0,
            "custom_parcel": 1 if row.custom_parcel else 0,
        })
    waiter = order.custom_last_ordered_by or order.owner
    waiter_name = frappe.db.get_value("User", waiter, "full_name") or waiter
    timestamp = str(order.custom_last_ordered_at or order.creation)
    if printer in groups:
        job = {"job_id": order.name + "::" + printer, "sales_order": order.name, "table_number": order.customer, "waiter_name": waiter_name, "order_datetime": timestamp, "printer_name": printer, "items": groups[printer], "order_note": order.remarks or ""}
        claim = frappe.new_doc(claim_doctype)
        claim.company = company
        claim.sales_order = so
        claim.printer_name = printer
        claim.request_user = user
        claim.status = "Processing"
        claim.payload_json = json.dumps(job, sort_keys=True)
        claim.insert(ignore_permissions=True)
        job["job_id"] = claim.name
        frappe.response["message"] = {"protocol_version": 2, "job": job}
# No automatic expiry or re-claim. Unknown physical outcome requires review.
