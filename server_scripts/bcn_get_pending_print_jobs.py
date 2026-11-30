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
printer_configs = {}
for counter in frappe.get_all("Kitchen Counter", fields=["name", "custom_printer_name", "custom_printer_ip", "custom_bluetooth_mac_address"], limit_page_length=0):
    p = (counter.custom_printer_name or "").strip()
    if p and ((counter.custom_printer_ip or "").strip() or (counter.custom_bluetooth_mac_address or "").strip()):
        printer_configs[counter.name] = p
group_counter_map = {}
for group in frappe.get_all("Item Group", fields=["name", "custom_oc_counter"], limit_page_length=0):
    group_counter_map[group.name] = (group.custom_oc_counter or "").strip()
jobs = []
orders = frappe.get_list("Sales Order", filters={"company": company, "docstatus": 0, "custom_restaurant_status": "Open"}, fields=["name", "customer", "owner", "creation", "custom_last_ordered_by", "custom_last_ordered_at", "remarks"], order_by="creation asc", page_length=100)
for order in orders:
    if frappe.db.exists(claim_doctype, {"sales_order": order.name, "status": "Processing"}):
        continue
    rows = frappe.db.sql("SELECT name, item_code, item_name, qty, custom_printed_qty, uom, custom_kitchen_note, custom_foc, custom_parcel FROM `tabSales Order Item` WHERE parent=%(so)s AND parenttype='Sales Order' AND parentfield='items' ORDER BY idx", {"so": order.name}, as_dict=True)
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
    for printer in groups:
        jobs.append({"job_id": order.name + "::" + printer, "sales_order": order.name, "table_number": order.customer, "waiter_name": waiter_name, "order_datetime": timestamp, "printer_name": printer, "items": groups[printer], "order_note": order.remarks or ""})
frappe.response["message"] = {"protocol_version": 2, "jobs": jobs, "count": len(jobs)}
