"""Report catalogue for the mobile app.

Each report is a column list plus a row builder over a set of employees and a
local date range. The app draws the same payload as a list or a table, and the
Excel export writes it unchanged - one definition, three views.
"""
import base64
from datetime import datetime, time, timedelta

from odoo import api, fields, models

# Column types the app knows how to format.
TEXT, DATE, TIME, NUMBER, MONEY, HOURS, KM, STATUS = (
    'text', 'date', 'time', 'number', 'money', 'hours', 'km', 'status')
# A picture: only in the PDF (the app and the Excel sheet leave it out).
IMAGE = 'image'


def col(key, label, kind=TEXT, total=False):
    return {'key': key, 'label': label, 'type': kind, 'total': total}


class FfAppReport(models.AbstractModel):
    _name = 'ff.app.report'
    _description = 'Field Force App Reports'

    # Reports that can also be downloaded as a PDF (the rest are Excel only).
    PDF_REPORTS = {'client_visit'}

    # ------------------------------------------------------------------
    # Catalogue
    # ------------------------------------------------------------------
    def _definitions(self):
        """key -> (title, description, icon, needed model, columns, builder)."""
        orders = ('Orders', 'Sale orders taken in the app', 'shopping_cart', 'sale.order', [
            col('date', 'Date', DATE), col('employee', 'Employee'), col('number', 'Number'),
            col('customer', 'Customer'), col('visit_type', 'Type', STATUS),
            col('amount', 'Amount', MONEY, True), col('status', 'Status', STATUS)], self._orders)
        demands = ('Demands', 'Demands taken from outlets', 'shopping_basket', 'ff.demand', [
            col('date', 'Date', DATE), col('employee', 'Employee'), col('number', 'Number'),
            col('customer', 'Outlet'), col('distributor', 'Distributor'), col('visit_type', 'Type', STATUS),
            col('units', 'Units', NUMBER, True), col('free', 'Free', NUMBER, True),
            col('amount', 'Value', MONEY, True),
            col('status', 'Status', STATUS)], self._demands)
        defs = {
            'attendance': ('Attendance', 'Punch in / out and hours worked per day', 'fingerprint', 'hr.attendance', [
                col('date', 'Date', DATE), col('employee', 'Employee'), col('check_in', 'In', TIME),
                col('check_out', 'Out', TIME), col('hours', 'Hours', HOURS, True), col('km', 'Distance', KM, True),
                col('status', 'Status', STATUS)], self._attendance),
            'visits': ('Customer visits', 'Every check-in, onsite or offsite', 'storefront', 'ff.visit', [
                col('date', 'Date', DATE), col('employee', 'Employee'), col('customer', 'Customer'),
                col('check_in', 'In', TIME), col('check_out', 'Out', TIME), col('minutes', 'Minutes', NUMBER, True),
                col('visit_type', 'Type', STATUS), col('distance', 'Away (m)', NUMBER),
                col('outcome', 'Outcome')], self._visits),
            'orders': orders,
            'demands': demands,
            'collections': ('Payment collections', 'Cash, online, cheque and PDC collected', 'payments',
                            'ff.collection', [
                col('date', 'Date', DATE), col('employee', 'Employee'), col('customer', 'Customer'),
                col('mode', 'Mode'), col('reference', 'Reference'), col('visit_type', 'Type', STATUS),
                col('amount', 'Amount', MONEY, True), col('status', 'Status', STATUS)], self._collections),
            'expenses': ('Expenses', 'Expense claims and their approval', 'receipt', 'ff.expense.claim', [
                col('date', 'Date', DATE), col('reference', 'Reference'), col('employee', 'Employee'),
                col('category', 'Type'), col('amount', 'Amount', MONEY, True), col('status', 'Status', STATUS)],
                self._expenses),
            'allowances': ('Travel allowance', 'Daily distance allowance claims', 'local_gas_station',
                           'ff.allowance.claim', [
                col('date', 'Date', DATE), col('reference', 'Reference'), col('employee', 'Employee'),
                col('km', 'Distance', KM, True), col('visits', 'Visits', NUMBER, True),
                col('amount', 'Amount', MONEY, True), col('status', 'Status', STATUS)], self._allowances),
            'leaves': ('Time off', 'Leave requests in the period', 'beach_access', 'hr.leave', [
                col('employee', 'Employee'), col('type', 'Leave type'), col('date', 'From', DATE),
                col('date_to', 'To', DATE), col('days', 'Days', NUMBER, True), col('status', 'Status', STATUS)],
                self._leaves),
            'distance': ('Distance travelled', 'GPS kilometres per day', 'route', 'ff.daily.track', [
                col('date', 'Date', DATE), col('employee', 'Employee'), col('km', 'Distance', KM, True),
                col('first', 'First ping', TIME), col('last', 'Last ping', TIME),
                col('pings', 'Pings', NUMBER, True)], self._distance),
            'customers': ('Customers added', 'New customers created from the app', 'add_business', 'res.partner', [
                col('date', 'Date', DATE), col('employee', 'Employee'), col('customer', 'Customer'),
                col('category', 'Category'), col('city', 'City'), col('phone', 'Phone'),
                col('status', 'Approval', STATUS)], self._customers),
        }
        if 'ff.task.log' in self.env:
            defs['tasks'] = ('Tasks', 'Field tasks completed in visits and ad-hoc', 'assignment', 'ff.task.log', [
                col('date', 'Date', DATE), col('time', 'Time', TIME), col('employee', 'Employee'), col('number', 'Number'),
                col('task', 'Task'), col('customer', 'Contact'),
                col('visit_type', 'Type', STATUS), col('result', 'Result'),
            ], self._tasks)
            defs['client_visit'] = ('Client Visit Report', 'Every client visit task with its photos, closing stock (CS) '
                                    'and new order (WT) per product', 'storefront', 'ff.task.log',
                                    self._client_visit_columns(), self._client_visit)
        return {key: value for key, value in defs.items() if value[3] in self.env}

    @api.model
    def ff_catalogue(self):
        # The app lists the one the company works with; both still run for the panel.
        hide = {'orders' if self._order_flow() == 'demand' and 'ff.demand' in self.env else 'demands',
                # Folded into the one summary report, which is split inside.
                'team_summary', 'daily_summary'}
        split = [{'key': k, 'label': v} for k, v in getattr(self, 'SUMMARY_BY', [])]
        return [dict({'key': key, 'title': d[0], 'description': d[1], 'icon': d[2], 'pdf': key in self.PDF_REPORTS},
                     **({'by': split} if key == 'summary' else {}))
                for key, d in self._definitions().items() if key not in hide]

    @api.model
    def ff_run(self, key, viewer, employees, start, end, by=None):
        """Rows of report ``key`` for ``employees``, local dates ``start``..``end`` inclusive.

        ``viewer`` is the app user; their timezone decides where a day begins.
        """
        # The viewer goes into the context before the builders are bound:
        # each one reads it to know where the viewer's day starts and ends.
        report = self.with_context(ff_report_viewer=viewer.id, ff_report_by=by)
        definition = report._definitions().get(key)
        if not definition:
            return None
        title, _description, _icon, _model, columns, builder = definition
        if end < start:
            start, end = end, start
        rows = builder(employees.sudo(), start, end) if employees else []
        if not self.env.context.get('ff_report_images'):
            columns = [column for column in columns if column['type'] != IMAGE]
        # The photos and documents behind a row: the app opens them from the row (``attachments``).
        ids = [row['_id'] for row in rows if row.get('_id')]
        if ids and _model in self.env:
            counts = dict(self.env['ir.attachment'].sudo()._read_group(
                [('res_model', '=', _model), ('res_id', 'in', ids)], ['res_id'], ['__count']))
            for row in rows:
                if row.get('_id') and counts.get(row['_id']):
                    row['attachments'] = [{'label': 'Photos', 'model': _model, 'id': row['_id'],
                                           'count': counts[row['_id']]}]
        totals = {column['key']: round(sum(row.get(column['key']) or 0 for row in rows), 2)
                  for column in columns if column['total']}
        return {
            'key': key,
            'title': title,
            'start': start.isoformat(),
            'end': end.isoformat(),
            'currency': viewer.company_id.currency_id.name,
            'columns': columns,
            'rows': rows,
            'totals': totals,
        }

    # ------------------------------------------------------------------
    # Helpers
    # ------------------------------------------------------------------
    def _order_flow(self):
        return self.env['ir.config_parameter'].sudo().get_param('ff_base.order_flow') or 'direct'

    def _viewer(self):
        return self.env['hr.employee'].sudo().browse(self.env.context.get('ff_report_viewer'))

    def _utc_bounds(self, start, end):
        """Naive-UTC [from, to) covering the local days ``start``..``end``."""
        low, _unused = self._viewer()._ff_day_bounds(start)
        _unused, high = self._viewer()._ff_day_bounds(end)
        return low, high

    @staticmethod
    def _local(employee, value):
        return employee._ff_to_local(value) if value else None

    @staticmethod
    def _label(record, field):
        return dict(record._fields[field]._description_selection(record.env)).get(record[field]) or ''

    # ------------------------------------------------------------------
    # Builders
    # ------------------------------------------------------------------
    def _attendance(self, employees, start, end):
        low, high = self._utc_bounds(start - timedelta(days=1), end)
        records = self.env['hr.attendance'].sudo().search(
            [('employee_id', 'in', employees.ids), ('check_in', '>=', low), ('check_in', '<', high)],
            order='check_in desc')
        tracks = {}
        if 'ff.daily.track' in self.env:
            for track in self.env['ff.daily.track'].sudo().search(
                    [('employee_id', 'in', employees.ids), ('date', '>=', start), ('date', '<=', end)]):
                tracks[(track.employee_id.id, track.date)] = track.distance_km
        rows, seen = [], set()
        for att in records.sorted('check_in'):
            local_in = self._local(att.employee_id, att.check_in)
            day = local_in.date()
            if not start <= day <= end:
                continue
            first_of_day = (att.employee_id.id, day) not in seen
            seen.add((att.employee_id.id, day))
            rows.append({
                'date': day.isoformat(), 'employee': att.employee_id.name,
                'check_in': local_in.strftime('%H:%M'),
                'check_out': self._local(att.employee_id, att.check_out).strftime('%H:%M') if att.check_out else None,
                'hours': round(att.worked_hours or 0.0, 2),
                # A day split over several punches still counts its kilometres once.
                'km': round(tracks.get((att.employee_id.id, day), 0.0), 1) if first_of_day else 0.0,
                'status': 'Checked out' if att.check_out else 'On duty',
            })
        # Approved time off, one row a day, so a calendar shows leave next to work.
        if 'hr.leave' in self.env:
            for leave in self.env['hr.leave'].sudo().search([
                    ('employee_id', 'in', employees.ids), ('state', '=', 'validate'),
                    ('request_date_from', '<=', end), ('request_date_to', '>=', start)]):
                day = max(leave.request_date_from, start)
                while day <= min(leave.request_date_to, end):
                    if (leave.employee_id.id, day) not in seen:
                        rows.append({'date': day.isoformat(), 'employee': leave.employee_id.name,
                                     'check_in': None, 'check_out': None, 'hours': 0.0, 'km': 0.0,
                                     'status': 'On leave'})
                    day += timedelta(days=1)
            rows.sort(key=lambda r: (r['date'], r['check_in'] or ''))
        rows.reverse()
        return rows

    def _visits(self, employees, start, end):
        low, high = self._utc_bounds(start, end)
        visits = self.env['ff.visit'].sudo().search(
            [('employee_id', 'in', employees.ids), ('check_in_at', '>=', low), ('check_in_at', '<', high)],
            order='check_in_at desc')
        rows = []
        for visit in visits:
            local_in = self._local(visit.employee_id, visit.check_in_at)
            rows.append({
                'date': local_in.date().isoformat(), 'employee': visit.employee_id.name,
                'customer': visit.partner_id.display_name,
                'check_in': local_in.strftime('%H:%M'),
                'check_out': self._local(visit.employee_id, visit.check_out_at).strftime('%H:%M')
                if visit.check_out_at else None,
                'minutes': visit.duration_min,
                'visit_type': self._label(visit, 'visit_type') if 'visit_type' in visit._fields else '',
                'distance': visit.distance_m,
                'outcome': visit.outcome_id.name or '',
                '_lat': visit.check_in_lat or visit.partner_id.partner_latitude or None,
                '_lng': visit.check_in_lng or visit.partner_id.partner_longitude or None,
            })
        return rows

    def _orders(self, employees, start, end):
        low, high = self._utc_bounds(start, end)
        orders = self.env['sale.order'].sudo().search(
            [('ff_employee_id', 'in', employees.ids), ('date_order', '>=', low), ('date_order', '<', high)],
            order='date_order desc')
        company = self._viewer().company_id
        return [{
            'date': self._local(order.ff_employee_id, order.date_order).date().isoformat(),
            'employee': order.ff_employee_id.name, 'number': order.name,
            'customer': order.partner_id.display_name,
            'visit_type': 'Onsite' if (order.ff_visit_id and order.ff_visit_id.visit_type == 'onsite') else 'Offsite',
            # Everything in the company currency, so the column can be totalled.
            'amount': order.currency_id._convert(order.amount_total, company.currency_id, company,
                                                 order.date_order.date()),
            'status': self._label(order, 'state'),
        } for order in orders]

    def _demands(self, employees, start, end):
        low, high = self._utc_bounds(start, end)
        demands = self.env['ff.demand'].sudo().search(
            [('employee_id', 'in', employees.ids), ('date', '>=', low), ('date', '<', high)], order='date desc')

        def units(demand, free):
            """Bottles sold (or given free), counted as My Team and the Employee report count them: onsite and
            offsite alike, nothing from a cancelled demand, free goods apart from what was sold."""
            if demand.state == 'cancelled':
                return 0.0
            return sum(line.quantity for line in demand.line_ids if bool(getattr(line, 'is_foc', False)) == free)

        return [{
            'date': self._local(demand.employee_id, demand.date).date().isoformat(),
            'employee': demand.employee_id.name, 'number': demand.name,
            'customer': demand.partner_id.display_name, 'distributor': demand.distributor_id.display_name or '',
            'visit_type': 'Onsite' if (demand.visit_id and demand.visit_id.visit_type == 'onsite') else 'Offsite',
            'units': units(demand, False), 'free': units(demand, True),
            'amount': 0.0 if demand.state == 'cancelled' else demand.amount_total,
            'status': self._label(demand, 'state'),
            '_lat': demand.partner_id.partner_latitude or None, '_lng': demand.partner_id.partner_longitude or None,
        } for demand in demands]

    def _collections(self, employees, start, end):
        low, high = self._utc_bounds(start, end)
        records = self.env['ff.collection'].sudo().search(
            [('employee_id', 'in', employees.ids), ('date', '>=', low), ('date', '<', high)], order='date desc')
        return [{
            'date': self._local(rec.employee_id, rec.date).date().isoformat(),
            'employee': rec.employee_id.name, 'customer': rec.partner_id.display_name,
            'mode': rec.mode_id.name, 'reference': rec.reference or '',
            'visit_type': 'Onsite' if (rec.visit_id and rec.visit_id.visit_type == 'onsite') else 'Offsite',
            'amount': 0.0 if rec.state == 'cancelled' else rec.amount,
            'status': self._label(rec, 'state'),
            '_lat': rec.latitude or rec.partner_id.partner_latitude or None,
            '_lng': rec.longitude or rec.partner_id.partner_longitude or None,
        } for rec in records]

    def _tasks(self, employees, start, end):
        if 'ff.task.log' not in self.env:
            return []
        low, high = self._utc_bounds(start, end)
        logs = self.env['ff.task.log'].sudo().search([
            ('employee_id', 'in', employees.ids), ('date', '>=', low), ('date', '<', high)], order='date desc')
        outcome_labels = {}
        for field in ('visit_outcome', 'meeting_result', 'lead_outcome'):
            outcome_labels[field] = dict(self.env['ff.task.log']._fields[field]._description_selection(self.env))

        def result(log):
            return (outcome_labels['visit_outcome'].get(log.visit_outcome)
                    or outcome_labels['meeting_result'].get(log.meeting_result)
                    or outcome_labels['lead_outcome'].get(log.lead_outcome) or '')

        return [{
            'date': self._local(l.employee_id, l.date).date().isoformat(),
            'time': self._local(l.employee_id, l.date).strftime('%H:%M'),
            'employee': l.employee_id.name,
            'number': l.name,
            'task': l.task_type_id.name or '',
            'customer': l.partner_id.display_name or '',
            'visit_type': 'Onsite' if (l.visit_id and l.visit_id.visit_type == 'onsite') else 'Offsite',
            'result': result(l),
            '_lat': l.latitude or l.partner_id.partner_latitude or None,
            '_lng': l.longitude or l.partner_id.partner_longitude or None,
            '_id': l.id,
        } for l in logs]

    def _expenses(self, employees, start, end):
        records = self.env['ff.expense.claim'].sudo().search(
            [('employee_id', 'in', employees.ids), ('date', '>=', start), ('date', '<=', end)], order='date desc')
        return [{
            'date': rec.date.isoformat(), 'reference': rec.ff_reference or '', 'employee': rec.employee_id.name,
            'category': rec.category_id.name, 'amount': rec.amount, 'status': self._label(rec, 'state'),
            '_id': rec.id,
        } for rec in records]

    def _allowances(self, employees, start, end):
        records = self.env['ff.allowance.claim'].sudo().search(
            [('employee_id', 'in', employees.ids), ('date', '>=', start), ('date', '<=', end)], order='date desc')
        return [{
            'date': rec.date.isoformat(), 'reference': rec.ff_reference or '', 'employee': rec.employee_id.name,
            'km': round(rec.distance_km, 1), 'visits': rec.visit_count, 'amount': rec.amount,
            'status': self._label(rec, 'state'),
        } for rec in records]

    def _leaves(self, employees, start, end):
        records = self.env['hr.leave'].sudo().search(
            [('employee_id', 'in', employees.ids), ('request_date_from', '<=', end),
             ('request_date_to', '>=', start)], order='request_date_from desc')
        return [{
            'employee': rec.employee_id.name, 'type': rec.holiday_status_id.name,
            'date': rec.request_date_from.isoformat() if rec.request_date_from else None,
            'date_to': rec.request_date_to.isoformat() if rec.request_date_to else None,
            'days': rec.number_of_days, 'status': self._label(rec, 'state'),
        } for rec in records]

    def _distance(self, employees, start, end):
        tracks = self.env['ff.daily.track'].sudo().search(
            [('employee_id', 'in', employees.ids), ('date', '>=', start), ('date', '<=', end)], order='date desc')
        return [{
            'date': track.date.isoformat(), 'employee': track.employee_id.name,
            'km': round(track.distance_km, 1),
            'first': self._local(track.employee_id, track.first_ping_at).strftime('%H:%M')
            if track.first_ping_at else None,
            'last': self._local(track.employee_id, track.last_ping_at).strftime('%H:%M')
            if track.last_ping_at else None,
            'pings': track.ping_count,
        } for track in tracks]

    def _customers(self, employees, start, end):
        low, high = self._utc_bounds(start, end)
        partners = self.env['res.partner'].sudo().with_context(active_test=False).search(
            [('ff_created_by_employee_id', 'in', employees.ids), ('create_date', '>=', low),
             ('create_date', '<', high)], order='create_date desc')
        return [{
            'date': self._local(partner.ff_created_by_employee_id, partner.create_date).date().isoformat(),
            'employee': partner.ff_created_by_employee_id.name, 'customer': partner.display_name,
            'category': partner.ff_category_id.name or '', 'city': partner.city or '',
            'phone': partner.phone or '', 'status': self._label(partner, 'ff_approval_state'),
            '_lat': partner.partner_latitude or None, '_lng': partner.partner_longitude or None,
        } for partner in partners]

    # ------------------------------------------------------------------
    # Client Visit Report: one row per client visit task, closing stock (CS) and new order (WT) per product
    # ------------------------------------------------------------------
    def _client_visit_products(self):
        """[(code, product ids)] of the flavours counted in a visit, in the order they are shown."""
        Product = self.env['product.product'].sudo()
        products = Product.ff_flavours() if hasattr(Product, 'ff_flavours') else Product.browse()
        codes = {}
        for product in products:
            tmpl = product.product_tmpl_id
            code = (tmpl.ff_code() if hasattr(tmpl, 'ff_code') else False) or product.default_code or product.name
            codes.setdefault(code, []).append(product.id)
        return list(codes.items())

    def _client_visit_columns(self):
        products = self._client_visit_products()
        columns = [
            col('employee', 'Employee Name'), col('manager', 'Manager Name'), col('designation', 'Designation'),
            col('date', 'Date', DATE), col('assigned_by', 'Assigned by'),
            col('status', 'Task Completion Status', STATUS),
            col('start', 'Start Time'), col('end', 'End Time'), col('exit', 'Location Exit Time'),
            col('description', 'Description'), col('number', 'Task ID'), col('created', 'Created Timestamp'),
            col('customer', 'Client/ Site Name'), col('modified', 'Last Modified Timestamp'),
            col('note', 'Add task description'), col('category', 'Category'), col('orders', 'Add Order'),
            col('photo', 'Add Photo', IMAGE),
        ]
        columns += [col('cs_%s' % code, '%s CS' % code, NUMBER) for code, _ids in products]
        columns += [col('cs_total', 'TOTAL CS', NUMBER, True), col('photo2', '2nd Picture', IMAGE)]
        columns += [col('wt_%s' % code, '%s WT' % code, NUMBER) for code, _ids in products]
        columns += [col('wt_total', 'TOTAL WT', NUMBER, True)]
        return columns

    def _picture(self, attachment):
        """A small copy of an attachment as a data URI for the PDF (nothing when it is not a picture)."""
        if not attachment or not (attachment.mimetype or '').startswith('image/'):
            return None
        raw = attachment.raw or base64.b64decode(attachment.datas or b'')
        if not raw:
            return None
        try:
            from odoo.tools import image_process
            small = image_process(raw, size=(220, 220), quality=65)
            if small:
                raw = small
        except Exception:  # noqa: BLE001 - a picture that cannot be shrunk is shown as it is
            pass
        return 'data:%s;base64,%s' % (attachment.mimetype or 'image/jpeg', base64.b64encode(raw).decode())

    def _client_visit(self, employees, start, end):
        env = self.env
        low, high = self._utc_bounds(start, end)
        products = self._client_visit_products()
        by_product = {pid: code for code, ids in products for pid in ids}
        images = bool(env.context.get('ff_report_images'))
        stamp = '%d-%m-%Y %I:%M:%S %p'
        logs = env['ff.task.log'].sudo().search([
            ('employee_id', 'in', employees.ids), ('task_code', '=', 'client_visit'),
            ('date', '>=', low), ('date', '<', high)], order='date')
        assigned = {}
        if 'ff.task' in env:
            for task in env['ff.task'].sudo().search([('field_log_id', 'in', logs.ids)]):
                assigned[task.field_log_id] = task
        pictures = {}
        if images and logs:
            # The photos of a visit live in three places: on the task itself, on the visit (its outcome) and on the
            # visit's steps (the photo step). Every one of them is looked at, the task's own first.
            Attachment = env['ir.attachment'].sudo()
            shots = {}

            def collect(model, ids):
                if not ids:
                    return
                for att in Attachment.search([('res_model', '=', model), ('res_id', 'in', list(ids)),
                                              ('mimetype', 'like', 'image/')], order='id'):
                    shots.setdefault((model, att.res_id), []).append(att)

            visits = logs.visit_id
            steps = env['ff.visit.step.record'].sudo().search([('visit_id', 'in', visits.ids)])                 if visits and 'ff.visit.step.record' in env else env['res.partner']
            collect('ff.task.log', logs.ids)
            collect('ff.visit', visits.ids)
            collect('ff.visit.step.record', steps.ids)
            steps_of = {}
            for step in steps:
                steps_of.setdefault(step.visit_id.id, []).append(step.id)
            for log in logs:
                found = list(shots.get(('ff.task.log', log.id), []))
                found += shots.get(('ff.visit', log.visit_id.id), [])
                for step_id in steps_of.get(log.visit_id.id, []):
                    found += shots.get(('ff.visit.step.record', step_id), [])
                pictures[log.id] = found

        def person(employee):
            designation = (employee.ff_designation_id.name if 'ff_designation_id' in employee._fields
                           and employee.ff_designation_id else False)
            return {
                'employee': employee.name,
                'manager': employee.parent_id.name or '',
                'designation': designation or employee.job_title or employee.job_id.name or '',
            }

        rows = []
        for log in logs:
            employee = log.employee_id
            task = assigned.get(log.id)
            visit = log.visit_id
            begin = visit.check_in_at if visit and visit.check_in_at else log.date
            finish = visit.check_out_at if visit and visit.check_out_at else log.date
            cs, wt = {}, {}
            for line in log.line_ids:
                code = by_product.get(line.product_id.id)
                if not code:
                    continue
                if line.kind == 'stock':
                    cs[code] = cs.get(code, 0) + line.quantity
                elif line.kind == 'order':
                    wt[code] = wt.get(code, 0) + line.quantity
            lead = getattr(log.partner_id, 'ff_category_type', '') == 'lead'
            if task and task.category:
                category = dict(task._fields['category'].selection).get(task.category)
            elif lead:
                category = 'New Lead' if log.lead_outcome in (False, 'onboarded') else 'Lead Follow-up'
            elif cs:
                category = 'Check Stock Availability'
            else:
                category = 'Client Visit'
            row = dict(person(employee), **{
                'date': self._local(employee, log.date).date().isoformat(),
                'assigned_by': (task.assigned_by_employee_id.name or task.assigned_by_id.name or 'SELF') if task else 'SELF',
                'status': 'COMPLETED',
                'start': self._local(employee, begin).strftime(stamp),
                'end': self._local(employee, finish).strftime(stamp),
                'exit': self._local(employee, finish).strftime(stamp),
                'description': log.task_type_id.name or 'Client Visit',
                'number': log.name,
                'created': self._local(employee, log.create_date).strftime(stamp),
                'customer': log.partner_id.display_name or '',
                'modified': self._local(employee, log.write_date).strftime(stamp),
                'note': log.outcome_note or log.description or log.demand_reason or log.meeting_update or '',
                'category': category,
                'orders': ', '.join(log.demand_ids.mapped('name') + log.order_ids.mapped('name')),
                'cs_total': sum(cs.values()), 'wt_total': sum(wt.values()),
                '_id': log.id,
            })
            for code, _ids in products:
                row['cs_%s' % code] = cs.get(code) or None
                row['wt_%s' % code] = wt.get(code) or None
            shots = pictures.get(log.id, [])
            row['photo'] = self._picture(shots[0]) if shots else None
            row['photo2'] = self._picture(shots[1]) if len(shots) > 1 else None
            rows.append(row)

        # Visits given as a task and not done yet.
        if 'ff.task' in env:
            for task in env['ff.task'].sudo().search([
                    ('employee_id', 'in', employees.ids), ('category', '=', 'client_visit'),
                    ('state', 'in', ('todo', 'in_progress')), ('date_deadline', '>=', start),
                    ('date_deadline', '<=', end)]):
                employee = task.employee_id
                row = dict(person(employee), **{
                    'date': task.date_deadline.isoformat(),
                    'assigned_by': task.assigned_by_employee_id.name or task.assigned_by_id.name or 'SELF',
                    'status': 'IN_PROGRESS' if task.state == 'in_progress' else 'NOT_STARTED',
                    'start': self._local(employee, task.started_at).strftime(stamp) if task.started_at else '',
                    'description': 'Client Visit', 'number': 'TASK-%s' % task.id,
                    'created': self._local(employee, task.create_date).strftime(stamp),
                    'customer': task.partner_id.display_name or '',
                    'modified': self._local(employee, task.write_date).strftime(stamp),
                    'note': task.description or '', 'category': 'Client Visit', 'cs_total': 0, 'wt_total': 0,
                })
                rows.append(row)
        rows.sort(key=lambda row: (row['date'], row['employee'], row.get('start') or ''))
        return rows

    # ------------------------------------------------------------------
    # PDF
    # ------------------------------------------------------------------
    @api.model
    def ff_pdf(self, data, who=''):
        """The report payload as a wide landscape PDF (bytes): one table, pictures included where the report has them."""
        import inspect
        from html import escape
        columns = data['columns']

        def show(column, value):
            if value is None or value == '':
                return ''
            if column['type'] == IMAGE:
                return '<img src="%s" style="height:46px"/>' % value
            if column['type'] == DATE:
                try:
                    return datetime.strptime(value, '%Y-%m-%d').strftime('%d-%m-%Y')
                except ValueError:
                    return escape(str(value))
            if column['type'] in (NUMBER, HOURS, KM):
                return ('%g' % value) if isinstance(value, (int, float)) else escape(str(value))
            if column['type'] == MONEY:
                return '%.2f' % value
            return escape(str(value))

        head = ''.join('<th>%s</th>' % escape(c['label']) for c in columns)
        body = ''.join('<tr>%s</tr>' % ''.join(
            ('<td class="n">%s</td>' if c['type'] in (NUMBER, MONEY) else '<td>%s</td>') % show(c, row.get(c['key']))
            for c in columns) for row in data['rows'])
        totals = ''
        if data.get('totals'):
            totals = '<tr class="t">%s</tr>' % ''.join(
                '<td class="n">%s</td>' % (('%g' % data['totals'][c['key']]) if c['key'] in data['totals']
                                           else ('Total' if i == 0 else '')) for i, c in enumerate(columns))
        html = (
            '<html><head><meta charset="utf-8"/><style>'
            'body{font-family:Arial,sans-serif;font-size:6px;margin:0}'
            'h2{font-size:14px;margin:0 0 2px}'
            'table{border-collapse:collapse;width:100%%}'
            'th{background:#E8EFFF;border:1px solid #9aa;padding:2px 3px;font-size:6px}'
            'td{border:1px solid #cbd;padding:2px 3px;vertical-align:middle}'
            'td.n{text-align:center}'
            'tr.t td{font-weight:bold;background:#f4f6fb}'
            '</style></head><body>'
            '<h2>%s</h2>'
            '<div style="font-size:8px;margin-bottom:4px"><b>Date Range:</b> %s to %s &nbsp; '
            '<b>Data Generated At:</b> %s%s</div>'
            '<table><tr>%s</tr>%s%s</table></body></html>') % (
            escape(data['title']), data['start'], data['end'], fields.Datetime.now().strftime('%d-%m-%Y %H:%M'),
            (' &nbsp; <b>For:</b> %s' % escape(who)) if who else '', head, body, totals)
        report = self.env['ir.actions.report'].sudo()
        kwargs = {}
        if 'landscape' in inspect.signature(report._run_wkhtmltopdf).parameters:
            kwargs['landscape'] = True
        return report._run_wkhtmltopdf([html], **kwargs)

    # ------------------------------------------------------------------
    # Excel
    # ------------------------------------------------------------------
    @api.model
    def ff_xlsx(self, data, who):
        """The report payload as an .xlsx file (bytes)."""
        import io

        import xlsxwriter

        buffer = io.BytesIO()
        book = xlsxwriter.Workbook(buffer, {'in_memory': True})
        sheet = book.add_worksheet(data['title'][:31])
        bold = book.add_format({'bold': True})
        title = book.add_format({'bold': True, 'font_size': 14})
        head = book.add_format({'bold': True, 'bg_color': '#E8EFFF', 'border': 1})
        money = book.add_format({'num_format': '#,##0.00'})
        number = book.add_format({'num_format': '#,##0.##'})
        date_fmt = book.add_format({'num_format': 'dd-mm-yyyy'})
        formats = {MONEY: money, HOURS: number, KM: number, NUMBER: number}

        sheet.write(0, 0, data['title'], title)
        sheet.write(1, 0, '%s to %s  -  %s' % (data['start'], data['end'], who))
        columns = data['columns']
        for index, column in enumerate(columns):
            label = column['label'] + (' (%s)' % data['currency'] if column['type'] == MONEY else '')
            sheet.write(3, index, label, head)
            sheet.set_column(index, index, 24 if column['type'] == TEXT else 14)
        row_no = 4
        for row in data['rows']:
            for index, column in enumerate(columns):
                value = row.get(column['key'])
                if value is None or value == '':
                    continue
                if column['type'] == DATE:
                    sheet.write_datetime(row_no, index, datetime.strptime(value, '%Y-%m-%d'), date_fmt)
                elif column['type'] in formats:
                    sheet.write_number(row_no, index, value, formats[column['type']])
                else:
                    sheet.write(row_no, index, value)
            row_no += 1
        if data['totals']:
            sheet.write(row_no, 0, 'Total', bold)
            for index, column in enumerate(columns):
                if column['key'] in data['totals']:
                    sheet.write_number(row_no, index, data['totals'][column['key']], formats.get(column['type'], bold))
        sheet.freeze_panes(4, 0)
        book.close()
        return buffer.getvalue()
