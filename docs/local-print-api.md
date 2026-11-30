# Local print API v1
Configure printers online first. Enable Local Print Server from Printer Settings or login page. Copy LAN URL and bearer token. Trusted isolated LAN only: HTTP is unencrypted; no public Wi-Fi or port forwarding. Reserve the worker IP. Stopping Auto Print or force-stopping the app stops the listener.
All endpoints require Authorization: Bearer <token>.
GET /health, GET /printers, GET /queue, GET /print/status?request_id=test-kitchen-001.
POST /print (application/json):
```json
{"request_id":"test-kitchen-001","print_type":"kitchen_order","printer_name":"Kitchen","table_number":"T-01","waiter_name":"Test","items":[{"item_name":"Fried Rice","qty":2,"uom":"Nos"}]}
```
Cashier: print_type cashier_bill, printer_name Cashier, html_content using existing receipt/item/summary markup, clearly labelled offline.
202 means queued. Repeat identical JSON with same ID to obtain status; changed payload returns 409. Printed means transport write completed, not verified physical output. Unknown requires manual review, never automatic retry. Deliberate reprint uses a new ID. Queue retains IDs (10,000 cap); do not clear app data with pending jobs.
Test without internet but with Wi-Fi: health, submit, status, duplicate, restart, duplicate again, invalid token, missing printer, interrupted print, then reconnect and verify online printing. Restaurant App and ERPNext reconciliation are not implemented here.

## Windows desktop
Run `flutter create --platforms=windows .` if the platform folder is absent, then `flutter pub get` and `flutter run -d windows`. The desktop worker uses a Dart timer instead of the Android/iOS background plugin. Wi-Fi TCP printers only for now. Keep the Windows app open (minimizing is fine); exiting stops the worker. Enable Local Print Server and test `http://127.0.0.1:8080/health` on the same computer with the bearer token. Allow private-network firewall access only if other LAN devices need to connect.
