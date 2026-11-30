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
job_id = (frappe.form_dict.get("job_id") or "").strip()
so = (frappe.form_dict.get("sales_order") or "").strip()
printer = (frappe.form_dict.get("printer_name") or "").strip()
if not job_id or not so or not printer:
    frappe.throw("Claim ID, Sales Order and Printer are required.")
if frappe.form_dict.get("success") not in (True, 1, "1", "true", "True"):
    frappe.throw("Uncertain print outcome: retain claim for manual review.")
visible = frappe.get_list("Sales Order", filters={"name": so, "company": company}, fields=["name", "customer"], page_length=1)
if not visible:
    frappe.throw("Sales Order not accessible.")
customer = visible[0].customer
frappe.db.sql("SELECT name FROM `tabCustomer` WHERE name=%(customer)s FOR UPDATE", {"customer": customer})
orders = frappe.db.sql("SELECT name, company, customer, docstatus FROM `tabSales Order` WHERE name=%(so)s FOR UPDATE", {"so": so}, as_dict=True)
if not orders or orders[0].company != company or orders[0].customer != customer:
    frappe.throw("Sales Order changed or not accessible.")
claims = frappe.db.sql("SELECT name, company, sales_order, printer_name, request_user, status, payload_json FROM `tabBCN Kitchen Print Claim` WHERE name=%(id)s FOR UPDATE", {"id": job_id}, as_dict=True)
if not claims:
    frappe.throw("Print claim not found.")
claim = claims[0]
if claim.company != company or claim.sales_order != so or claim.printer_name != printer or claim.request_user != user:
    frappe.throw("Print claim not accessible.")
snapshot = json.loads(claim.payload_json)
requested = json.loads(frappe.form_dict.get("items") or "[]")
expected = []
for row in snapshot["items"]:
    expected.append({"row_name": row["row_name"], "qty": row["qty"]})
if requested != expected:
    frappe.throw("ACK does not match claimed print items.")
duplicate = claim.status == "Printed"
if not duplicate:
    if claim.status != "Processing" or orders[0].docstatus not in (0, 1):
        frappe.throw("Print claim requires manual review.")
    for row in expected:
        items = frappe.db.sql("SELECT name, qty, custom_printed_qty FROM `tabSales Order Item` WHERE name=%(row)s AND parent=%(so)s AND parenttype='Sales Order' AND parentfield='items' FOR UPDATE", {"row": row["row_name"], "so": so}, as_dict=True)
        if not items:
            frappe.throw("Claimed item no longer exists; manual review required.")
        current = frappe.utils.flt(items[0].qty)
        previous = frappe.utils.flt(items[0].custom_printed_qty)
        new_qty = previous + frappe.utils.flt(row["qty"])
        if previous < 0 or new_qty > current + 0.000001:
            frappe.throw("Claimed quantity conflicts with current order; manual review required.")
        frappe.db.set_value("Sales Order Item", row["row_name"], "custom_printed_qty", min(current, new_qty), update_modified=False)
    frappe.db.set_value(claim_doctype, job_id, "status", "Printed")
frappe.response["message"] = {"success": True, "job_id": job_id, "status": "Printed", "duplicate": duplicate}
# Successful POST commits claim and quantity together. No manual commit.
