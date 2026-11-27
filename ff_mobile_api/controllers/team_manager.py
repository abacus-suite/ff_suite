"""Manager mode: My Team, the Team Beat Plan detail and the Employee report (with Excel)."""
import io
import time as clock
from odoo import fields, http
from odoo.http import request

from odoo.addons.ff_base.tools import to_iso

from .clients import client_domain
from .common import ApiError, api_route, ok, ref


def _dates(employee, start, end):
    today = employee._ff_today()
    try:
        low = fields.Date.to_date(start) if start else today.replace(day=1)
        high = fields.Date.to_date(end) if end else today
    except ValueError:
        raise ApiError('Dates must be YYYY-MM-DD.')
    if high < low:
        low, high = high, low
    return low, high


def _member(employee, member_id):
    """Someone in the manager's team, or the manager."""
    person = request.env['hr.employee'].sudo().browse(int(member_id)).exists()
    allowed = employee | employee._ff_subordinates()
    if not person or person not in allowed:
        raise ApiError('That person is not in your team.', 403, 'forbidden')
    return person


def _bottles(env, person, low, high):
    if 'ff.field.target' in env:
        return env['ff.field.target'].sudo().ff_actual(person, low, high)
    return {'bottles': 0, 'outlets': 0}


def _overdue(env, viewer, today):
    """Outlet and distributor overdue money for what the viewer can see."""
    if 'account.move' not in env:
        return {'total': 0.0, 'outlet': 0.0, 'distributor': 0.0}
    partners = env['res.partner'].sudo().search(client_domain(viewer))
    families = partners.mapped('commercial_partner_id')
    if not families:
        return {'total': 0.0, 'outlet': 0.0, 'distributor': 0.0}
    moves = env['account.move'].sudo().search([
        ('move_type', '=', 'out_invoice'), ('state', '=', 'posted'),
        ('payment_state', 'in', ('not_paid', 'partial')), ('invoice_date_due', '<', today),
        ('partner_id', 'child_of', families.ids), ('company_id', '=', viewer.company_id.id)])
    out = {'total': 0.0, 'outlet': 0.0, 'distributor': 0.0}
    for move in moves:
        kind = 'distributor' if getattr(move.partner_id.commercial_partner_id, 'ff_category_type', '') == 'distributor' \
            else 'outlet'
        out[kind] += move.amount_residual
        out['total'] += move.amount_residual
    return {k: round(v, 2) for k, v in out.items()}


def _add_ordered_bottles(env, person, start, end, rows):
    """``bottles`` on each visit row: what the person took as demand from that outlet that day (free goods apart)."""
    if 'ff.demand.line' not in env:
        return
    ordered = {}
    for line in env['ff.demand.line'].sudo().search([
            ('employee_id', '=', person.id), ('date', '>=', start), ('date', '<', end), ('state', '!=', 'cancelled')]):
        if getattr(line, 'is_foc', False):
            continue
        key = (line.partner_id.id, person._ff_to_local(line.date).date().isoformat())
        ordered[key] = ordered.get(key, 0) + line.quantity
    for row in rows:
        outlet = row.get('outlet') or {}
        row['bottles'] = ordered.get((outlet.get('id'), row['date'])) or None


def _add_collected(env, person, tasks, rows):
    """``collected`` on finished payment tasks: the money taken from that customer on the day the task was done."""
    if 'ff.collection' not in env:
        return
    by_id = {t.id: t for t in tasks}
    for row in rows:
        task = by_id.get(row['id'])
        if not task or task.state != 'done' or not task.partner_id or not task.done_at \
                or getattr(task, 'category', False) != 'collect_payment':
            continue
        low, high = person._ff_day_bounds(person._ff_to_local(task.done_at).date())
        money = env['ff.collection'].sudo().search([
            ('employee_id', '=', person.id), ('partner_id', '=', task.partner_id.id), ('date', '>=', low),
            ('date', '<', high), ('state', '!=', 'cancelled')])
        if money:
            row['collected'] = round(sum(money.mapped('amount')), 2)
            row['currency'] = person.company_id.currency_id.name


def _visit_rows(env, person, start, end, planned_lines):
    """The visits of the period: every outlet planned on a beat (visited when the person checked in there that day),
    then the visits made outside the plan. An offsite visit does not count as visited.

    ``type`` is what the app files each one under: Beat Route (Onsite / Offsite), Distributor Visit, New Visit or
    Follow up."""
    def day_of(visit):
        return person._ff_to_local(visit.check_in_at).date()

    def is_distributor(partner):
        return bool(('ff_is_distributor' in partner._fields and partner.ff_is_distributor)
                    or getattr(partner, 'ff_category_type', '') == 'distributor')

    Visit = env['ff.visit'].sudo()
    made = Visit.search([('employee_id', '=', person.id), ('check_in_at', '>=', start), ('check_in_at', '<', end)],
                        order='check_in_at')
    by_day = {}
    for visit in made:
        by_day.setdefault((visit.partner_id.id, day_of(visit)), []).append(visit)

    rows, planned = [], set()
    for line in (planned_lines.sorted(lambda l: (l.day_id.date, l.id)) if planned_lines else []):
        key = (line.partner_id.id, line.day_id.date)
        if key in planned:
            continue  # the same outlet on two beats of one day is one visit
        planned.add(key)
        there = by_day.get(key) or ([line.visit_id] if line.visit_id else [])
        onsite = [v for v in there if v.visit_type != 'offsite' and not v.ff_unfinished]
        if is_distributor(line.partner_id):
            kind = 'Distributor Visit'
        else:
            kind = 'Onsite' if onsite else ('Offsite' if there else '')
        rows.append({'date': line.day_id.date.isoformat(), 'outlet': ref(line.partner_id),
                     'beat': line.day_id.beat_id.name or None, 'done': bool(onsite),
                     'type': kind, 'visit_type': kind.lower() or None})

    for (partner_id, day), there in by_day.items():
        if (partner_id, day) in planned or not any(v.visit_type != 'offsite' and not v.ff_unfinished for v in there):
            continue
        partner = there[0].partner_id
        if not partner:
            continue
        if is_distributor(partner):
            kind = 'Distributor Visit'
        elif getattr(partner, 'ff_category_type', '') == 'lead' and Visit.search_count(
                [('employee_id', '=', person.id), ('partner_id', '=', partner.id),
                 ('check_in_at', '<', there[0].check_in_at)], limit=1):
            kind = 'Follow up'
        else:
            kind = 'New Visit'
        rows.append({'date': day.isoformat(), 'outlet': ref(partner), 'beat': None, 'done': True,
                     'type': kind, 'visit_type': kind.lower()})
    return sorted(rows, key=lambda row: row['date'])


def _report_data(env, employee, person, low, high):
    """Everything the Employee report shows for one person between two dates."""
    start = employee._ff_day_bounds(low)[0]
    end = employee._ff_day_bounds(high)[1]
    sudo = lambda model: env[model].sudo() if model in env else None  # noqa: E731

    # ---- attendance: days worked, late days, hours, distance
    days, late_days, hours, km = {}, {}, 0.0, 0.0
    if 'hr.attendance' in env:
        for att in env['hr.attendance'].sudo().search([
                ('employee_id', '=', person.id), ('check_in', '>=', start), ('check_in', '<', end)], order='check_in'):
            day = att.check_in.date().isoformat()
            row = days.setdefault(day, {'date': day, 'in_at': to_iso(att.check_in), 'out_at': None,
                                        'hours': 0.0, 'late': False, 'km': 0.0,
                                        'place': getattr(att, 'ff_in_address', None) or None})
            row['hours'] = round(row['hours'] + (att.worked_hours or 0.0), 2)
            row['out_at'] = to_iso(att.check_out) if att.check_out else row['out_at']
            row['km'] = round(row['km'] + (getattr(att, 'ff_odometer_km', 0.0) or 0.0), 1)
            late_min = getattr(att, 'ff_late_minutes', 0)
            shift = getattr(att, 'ff_shift_id', None) or getattr(att.employee_id, 'ff_shift_id', None)
            if not late_min and shift and att.check_in and att.employee_id:
                local_in = att.employee_id._ff_to_local(att.check_in)
                shift_hours, shift_mins = divmod(shift._ff_start_minutes(), 60)
                start_dt = local_in.replace(hour=shift_hours, minute=shift_mins, second=0, microsecond=0)
                late_min = max(0, int((local_in - start_dt).total_seconds() // 60))
            is_late = getattr(att, 'ff_day_status', '') == 'late' or (late_min > shift.grace_minutes if shift else late_min > 0)
            if is_late:
                row['late'] = True
                row['late_minutes'] = late_min
                late_days[day] = row
            hours += att.worked_hours or 0.0
            km += getattr(att, 'ff_odometer_km', 0.0) or 0.0

    # ---- beats and territories worked in the period
    lines = sudo('ff.route.plan.customer')
    planned_lines = lines.search([('day_id.employee_id', '=', person.id), ('day_id.date', '>=', low),
                                  ('day_id.date', '<=', high), ('selected', '=', True)]) if lines is not None \
        else env['res.partner']
    beats = planned_lines.mapped('day_id.beat_id') if planned_lines else env['ff.beat']
    # The app's Territory is the District / Territory: of the beats worked, else of the outlets planned, else the
    # ones the person is mapped to (so it is not blank on a day whose beat names none).
    territories = beats.mapped('district_id') if beats and 'district_id' in beats._fields else env['res.partner'].browse()
    if not territories and planned_lines:
        partners = planned_lines.mapped('partner_id')
        if 'ff_district_id' in partners._fields:
            territories = partners.mapped('ff_district_id')
    if not territories and 'ff_district_ids' in person._fields:
        mine = person.sudo()
        territories = mine.ff_district_ids or mine.ff_secondary_district_ids
    visit_rows = _visit_rows(env, person, start, end, planned_lines)
    _add_ordered_bottles(env, person, start, end, visit_rows)
    visits_done = len([row for row in visit_rows if row['done']])

    # ---- tasks
    task_total = task_done = 0
    task_rows = []
    if 'ff.task' in env:
        tasks = env['ff.task'].sudo().search([
            ('employee_id', '=', person.id), ('date_deadline', '>=', low), ('date_deadline', '<=', high)])
        task_total = len(tasks)
        task_done = len(tasks.filtered(lambda t: t.state == 'done'))
        task_rows = [{'id': t.id, 'name': t.name, 'due': t.date_deadline.isoformat() if t.date_deadline else None,
                      'state': t.state,
                      'type': 'Onsite' if (t.visit_id and t.visit_id.visit_type == 'onsite') else 'Offsite',
                      'visit_type': t.visit_id.visit_type if (t.visit_id and t.visit_id.visit_type) else 'offsite',
                      # Every field of the task, for the downloaded report.
                      'category': dict(t._fields['category'].selection).get(t.category) if 'category' in t._fields
                      and t.category else None,
                      'description': t.description or None, 'customer': t.partner_id.display_name or None,
                      'priority': dict(t._fields['priority'].selection).get(t.priority or '0'),
                      'assigned_by': t.assigned_by_employee_id.name or t.assigned_by_id.name or None,
                      'started_at': to_iso(t.started_at), 'done_at': to_iso(t.done_at), 'done_note': t.done_note or None,
                      'photos': env['ir.attachment'].sudo().search_count([('res_model', '=', 'ff.task'),
                                                                          ('res_id', '=', t.id)])}
                     for t in tasks]
        _add_collected(env, person, tasks, task_rows)

    # Adhoc tasks the person did on their own (nobody assigned them): they are tasks too, and done.
    if 'ff.task.log' in env:
        linked = []
        if 'ff.task' in env and 'field_log_id' in env['ff.task']._fields:
            linked = env['ff.task'].sudo().search([('employee_id', '=', person.id),
                                                   ('field_log_id', '!=', False)]).mapped('field_log_id')
        for log in env['ff.task.log'].sudo().search([
                ('employee_id', '=', person.id), ('task_code', '=', 'adhoc'), ('date', '>=', start),
                ('date', '<', end), ('id', 'not in', linked)], order='date'):
            onsite = bool(log.visit_id and log.visit_id.visit_type == 'onsite')
            customer = log.partner_id.display_name or None
            task_rows.append({
                'id': log.id, 'name': ' · '.join(x for x in (log.task_type_id.name or 'Adhoc Task', customer) if x),
                'due': person._ff_to_local(log.date).date().isoformat(), 'state': 'done',
                'type': 'Onsite' if onsite else 'Offsite', 'visit_type': 'onsite' if onsite else 'offsite',
                'category': 'Adhoc Task', 'description': log.description or log.outcome_note or None,
                'customer': customer, 'priority': None, 'assigned_by': 'Self', 'started_at': to_iso(log.date),
                'done_at': to_iso(log.date), 'done_note': log.outcome_note or None, 'photos': log.photo_count})
            task_total += 1
            task_done += 1

    # ---- sales and onboarding
    actual = _bottles(env, person, low, high)
    pos = 0
    if 'ff.demand' in env:
        pos = env['ff.demand'].sudo().search_count([
            ('employee_id', '=', person.id), ('date', '>=', start), ('date', '<', end), ('state', '!=', 'cancelled'),
            ('partner_id.ff_category_type', '=', 'distributor')])
    leads = env['res.partner'].sudo().with_context(active_test=False).search_count([
        ('ff_created_by_employee_id', '=', person.id), ('ff_category_type', '=', 'lead'),
        ('create_date', '>=', start), ('create_date', '<', end)])
    expenses = 0.0
    if 'ff.expense.claim' in env:
        claims = env['ff.expense.claim'].sudo().search([
            ('employee_id', '=', person.id), ('date', '>=', low), ('date', '<=', high), ('state', '!=', 'rejected')]) \
            if 'date' in env['ff.expense.claim']._fields else env['ff.expense.claim']
        expenses = round(sum(claims.mapped('amount')), 2)

    # ---- the lists behind the boxes (bottles, outlets, POs, leads, expenses)
    bottle_rows, outlet_rows, po_rows, lead_rows, expense_rows = [], [], [], [], []
    if 'ff.demand.line' in env:
        by_product = {}
        for line in env['ff.demand.line'].sudo().search([
                ('employee_id', '=', person.id), ('date', '>=', start), ('date', '<', end), ('state', '!=', 'cancelled')]):
            if getattr(line, 'is_foc', False):
                continue
            row = by_product.setdefault(line.product_id.id, {
                'product': line.product_id.display_name, 'code': line.product_id.product_tmpl_id.ff_code() or None,
                'qty': 0.0})
            row['qty'] += line.quantity
        bottle_rows = sorted(({'product': r['product'], 'code': r['code'], 'qty': int(round(r['qty']))}
                              for r in by_product.values()), key=lambda r: r['product'] or '')
    Partner = env['res.partner'].sudo().with_context(active_test=False)
    if 'ff_onboarded_date' in Partner._fields:
        for partner in Partner.search([('ff_created_by_employee_id', '=', person.id), ('ff_onboarded_date', '>=', low),
                                       ('ff_onboarded_date', '<=', high)], order='ff_onboarded_date desc'):
            outlet_rows.append({
                'id': partner.id, 'name': partner.name, 'onboarded_date': to_iso(partner.ff_onboarded_date),
                'category': partner.ff_category_id.name or None,
                'business_category': partner.ff_outlet_category_id.name
                if 'ff_outlet_category_id' in partner._fields and partner.ff_outlet_category_id else None,
                'mrp_category': partner.ff_mrp_id.name if 'ff_mrp_id' in partner._fields and partner.ff_mrp_id else None})
    if 'ff.demand' in env:
        for demand in env['ff.demand'].sudo().search([
                ('employee_id', '=', person.id), ('date', '>=', start), ('date', '<', end), ('state', '!=', 'cancelled'),
                ('partner_id.ff_category_type', '=', 'distributor')], order='date desc'):
            po_rows.append({
                'id': demand.id, 'name': demand.name, 'date': to_iso(demand.date), 'outlet': demand.partner_id.name,
                'distributor': demand.distributor_id.name or demand.partner_id.name,
                'qty': int(round(sum(l.quantity for l in demand.line_ids if not getattr(l, 'is_foc', False)))),
                'amount': demand.amount_total, 'status': dict(demand._fields['state'].selection).get(demand.state)})
    for partner in Partner.search([('ff_created_by_employee_id', '=', person.id), ('ff_category_type', '=', 'lead'),
                                   ('create_date', '>=', start), ('create_date', '<', end)], order='create_date desc'):
        lead_rows.append({
            'id': partner.id, 'name': partner.name, 'category': partner.ff_category_id.name or None,
            'area': (partner.ff_area_id.name if 'ff_area_id' in partner._fields and partner.ff_area_id else None)
            or partner.city or None,
            'date': to_iso(partner.create_date), 'status': dict(partner._fields['ff_status'].selection).get(partner.ff_status)
            if 'ff_status' in partner._fields and partner.ff_status else None})
    if 'ff.expense.claim' in env and 'date' in env['ff.expense.claim']._fields:
        for claim in env['ff.expense.claim'].sudo().search([
                ('employee_id', '=', person.id), ('date', '>=', low), ('date', '<=', high), ('state', '!=', 'rejected')],
                order='date desc'):
            expense_rows.append({
                'id': claim.id, 'category': claim.category_id.name, 'sub_category': claim.sub_category_id.name or None,
                'date': to_iso(claim.date), 'description': claim.note or None, 'amount': claim.amount,
                'status': dict(claim._fields['state'].selection).get(claim.state)})

    return {
        'employee': dict(ref(person), job=person.job_title or person.ff_designation_id.name or None),
        'from': low.isoformat(), 'to': high.isoformat(),
        'currency': employee.company_id.currency_id.name,
        'territories': [t.name for t in territories],
        'routes': [b.name for b in beats],
        'days_worked': len(days), 'late_days': len(late_days),
        'distance_km': round(km, 1), 'hours': round(hours, 2),
        'visits': {'done': visits_done, 'planned': len(visit_rows)},
        'tasks': {'done': task_done, 'total': task_total},
        'bottles': actual['bottles'], 'outlets': actual['outlets'],
        'pos_to_distributor': pos, 'new_leads': leads, 'expenses': expenses,
        'details': {
            'days': sorted(days.values(), key=lambda r: r['date']),
            'late': sorted(late_days.values(), key=lambda r: r['date']),
            'visits': visit_rows, 'tasks': task_rows,
            'bottles': bottle_rows, 'outlets': outlet_rows, 'pos': po_rows, 'leads': lead_rows,
            'expenses': expense_rows,
            'routes': [{'name': b.name, 'territory': _beat_territory(b, planned_lines)} for b in beats],
        },
    }


def _beat_territory(beat, planned_lines):
    """The District / Territory of one beat: its own, else that of the outlets planned on it, else its City / Town."""
    if 'district_id' in beat._fields and beat.district_id:
        return beat.district_id.name
    partners = planned_lines.filtered(lambda l: l.day_id.beat_id == beat).mapped('partner_id') if planned_lines else None
    if partners and 'ff_district_id' in partners._fields and partners.ff_district_id:
        return ', '.join(partners.mapped('ff_district_id.name'))
    if 'territory_id' in beat._fields and beat.territory_id:
        return beat.territory_id.name
    return None


_OUTLET_HEADS = ['Outlet', 'Onboarded', 'Type', 'Business category', 'MRP']


def _outlet_table(rows):
    return [[r['name'], (r.get('onboarded_date') or '')[:10], r.get('category') or '', r.get('business_category') or '',
             r.get('mrp_category') or ''] for r in rows]


def _outlets_html(data):
    """The onboarded outlets alone, with their number."""
    from html import escape
    rows = _outlet_table(data['details']['outlets'])
    border = 'border:1px solid #999;padding:4px 6px'
    head = ''.join('<th style="%s;background:#1A56DB;color:#fff">%s</th>' % (border, h) for h in _OUTLET_HEADS)
    body_rows = ''.join('<tr>%s</tr>' % ''.join('<td style="%s">%s</td>' % (border, escape(str(v))) for v in row)
                        for row in rows)
    return ('<html><head><meta charset="utf-8"/></head><body style="font-family:Arial;font-size:11px">'
            '<h2>Onboarded outlets - %s</h2><div>%s to %s</div><p><b>Outlet count: %s</b></p>'
            '<table style="border-collapse:collapse;width:100%%"><tr>%s</tr>%s</table></body></html>') % (
        escape(data['employee']['name']), data['from'], data['to'], len(rows), head, body_rows)


def _outlets_xlsx(data):
    import xlsxwriter
    stream = io.BytesIO()
    book = xlsxwriter.Workbook(stream, {'in_memory': True})
    head = book.add_format({'bold': True, 'bg_color': '#1A56DB', 'font_color': 'white', 'border': 1})
    cell = book.add_format({'border': 1})
    title = book.add_format({'bold': True, 'font_size': 14})
    rows = _outlet_table(data['details']['outlets'])
    sheet = book.add_worksheet('Onboarded outlets')
    sheet.write(0, 0, 'Onboarded outlets - %s' % data['employee']['name'], title)
    sheet.write(1, 0, '%s to %s' % (data['from'], data['to']))
    sheet.write(2, 0, 'Outlet count: %s' % len(rows))
    for column, name in enumerate(_OUTLET_HEADS):
        sheet.write(4, column, name, head)
    for number, row in enumerate(rows, start=5):
        for column, value in enumerate(row):
            sheet.write(number, column, value, cell)
    sheet.set_column(0, 0, 34)
    sheet.set_column(1, len(_OUTLET_HEADS) - 1, 20)
    book.close()
    return stream.getvalue()


def _report_html(data):
    """The Employee report as a page for the PDF: the figures, then one table per list."""
    from html import escape

    def cell(value):
        return '<td style="border:1px solid #999;padding:3px 6px">%s</td>' % escape(str(value if value is not None else ''))

    def table(title, heads, rows):
        if not rows:
            return ''
        head = ''.join('<th style="border:1px solid #999;padding:3px 6px;background:#1A56DB;color:#fff">%s</th>'
                       % escape(h) for h in heads)
        return '<h3>%s</h3><table style="border-collapse:collapse;width:100%%;font-size:10px"><tr>%s</tr>%s</table>' % (
            escape(title), head, ''.join('<tr>%s</tr>' % ''.join(cell(v) for v in row) for row in rows))

    d, det = data, data['details']
    facts = [('Territory', ', '.join(d['territories'])), ('Route', ', '.join(d['routes'])),
             ('Days worked', d['days_worked']), ('Late days', d['late_days']), ('Distance (km)', d['distance_km']),
             ('Hours', d['hours']), ('Visits (done / planned)', '%s / %s' % (d['visits']['done'], d['visits']['planned'])),
             ('Tasks (done / total)', '%s / %s' % (d['tasks']['done'], d['tasks']['total'])),
             ('Bottles sold', d['bottles']), ('Onboarded outlets', d['outlets']),
             ('POs to distributor', d['pos_to_distributor']), ('New leads', d['new_leads']), ('Expenses', d['expenses'])]
    parts = [
        '<html><head><meta charset="utf-8"/></head><body style="font-family:Arial;font-size:11px">',
        '<h2>Employee report - %s</h2><div>%s to %s</div><br/>' % (escape(d['employee']['name']), d['from'], d['to']),
        '<table style="border-collapse:collapse">%s</table>' % ''.join(
            '<tr><td style="border:1px solid #999;padding:3px 8px;font-weight:bold">%s</td>%s</tr>' % (escape(k), cell(v))
            for k, v in facts),
        table('Tasks', ['Task', 'Category', 'Customer', 'Due', 'Status', 'Finished'],
              [[t['name'], t.get('category'), t.get('customer'), t['due'], t['state'], t.get('done_at')] for t in det['tasks']]),
        table('Bottles sold', ['Flavour', 'Bottles'], [[r['product'], r['qty']] for r in det['bottles']]),
        table('Onboarded outlets', _OUTLET_HEADS, _outlet_table(det['outlets'])),
        table('POs to distributor', ['PO', 'Distributor', 'Bottles', 'Amount', 'Status'],
              [[r['name'], r.get('distributor'), r['qty'], r['amount'], r.get('status')] for r in det['pos']]),
        table('New leads', ['Lead', 'Category', 'Area', 'Status'],
              [[r['name'], r.get('category'), r.get('area'), r.get('status')] for r in det['leads']]),
        table('Expenses', ['Category', 'Date', 'Amount', 'Status'],
              [[r['category'], r.get('date'), r['amount'], r.get('status')] for r in det['expenses']]),
        '</body></html>']
    return ''.join(parts)


def _report_xlsx(data):
    import xlsxwriter
    stream = io.BytesIO()
    book = xlsxwriter.Workbook(stream, {'in_memory': True})
    head = book.add_format({'bold': True, 'bg_color': '#1A56DB', 'font_color': 'white', 'border': 1})
    cell = book.add_format({'border': 1})
    bold = book.add_format({'bold': True, 'border': 1})
    title = book.add_format({'bold': True, 'font_size': 14})
    sheet = book.add_worksheet('Employee report')
    sheet.write(0, 0, 'Employee report - %s' % data['employee']['name'], title)
    sheet.write(1, 0, '%s to %s' % (data['from'], data['to']))
    rows = [
        ('Territory', ', '.join(data['territories'])), ('Route', ', '.join(data['routes'])),
        ('Days worked', data['days_worked']), ('Late days', data['late_days']),
        ('Distance (km)', data['distance_km']), ('Hours', data['hours']),
        ('Visits (done / planned)', '%s / %s' % (data['visits']['done'], data['visits']['planned'])),
        ('Tasks (done / total)', '%s / %s' % (data['tasks']['done'], data['tasks']['total'])),
        ('Bottles sold', data['bottles']), ('Onboarded outlets', data['outlets']),
        ('POs to distributor', data['pos_to_distributor']), ('New leads', data['new_leads']),
        ('Expenses', data['expenses']),
    ]
    for i, (k, v) in enumerate(rows, start=3):
        sheet.write(i, 0, k, bold)
        sheet.write(i, 1, v, cell)
    sheet.set_column(0, 0, 28)
    sheet.set_column(1, 1, 36)

    def table(name, titles, data_rows):
        ws = book.add_worksheet(name)
        for c, t in enumerate(titles):
            ws.write(0, c, t, head)
        for r, values in enumerate(data_rows, start=1):
            for c, v in enumerate(values):
                ws.write(r, c, v, cell)
        ws.set_column(0, len(titles) - 1, 22)

    table('Days worked', ['Date', 'In', 'Out', 'Hours', 'Late', 'Km', 'Place'],
          [[d['date'], d['in_at'] or '', d['out_at'] or '', d['hours'], 'Yes' if d['late'] else '', d['km'],
            d['place'] or ''] for d in data['details']['days']])
    table('Visits', ['Date', 'Outlet', 'Beat', 'Visited', 'Type'],
          [[v['date'], v['outlet']['name'], v['beat'] or '', 'Yes' if v['done'] else 'No', v.get('type') or '']
           for v in data['details']['visits']])
    table('Tasks', ['Task', 'Category', 'Customer', 'Description', 'Priority', 'Assigned by', 'Due', 'Type', 'Status',
                    'Started', 'Finished', 'Completion note', 'Photos'],
          [[t['name'], t.get('category') or '', t.get('customer') or '', t.get('description') or '',
            t.get('priority') or '', t.get('assigned_by') or '', t['due'] or '', t.get('type') or '', t['state'],
            t.get('started_at') or '', t.get('done_at') or '', t.get('done_note') or '', t.get('photos') or 0]
           for t in data['details']['tasks']])
    detail = data['details']
    table('Bottles sold', ['Flavour', 'Code', 'Bottles'],
          [[r['product'], r.get('code') or '', r['qty']] for r in detail['bottles']])
    table('Onboarded outlets', ['Outlet', 'Onboarded', 'Category', 'MRP category'],
          [[r['name'], r.get('onboarded_date') or '', r.get('category') or '', r.get('mrp_category') or '']
           for r in detail['outlets']])
    table('POs to distributor', ['PO', 'Date', 'Outlet', 'Distributor', 'Bottles', 'Amount', 'Status'],
          [[r['name'], r.get('date') or '', r.get('outlet') or '', r.get('distributor') or '', r['qty'], r['amount'],
            r.get('status') or ''] for r in detail['pos']])
    table('New leads', ['Lead', 'Category', 'Area', 'Added', 'Status'],
          [[r['name'], r.get('category') or '', r.get('area') or '', r.get('date') or '', r.get('status') or '']
           for r in detail['leads']])
    table('Expenses', ['Category', 'Sub category', 'Date', 'Description', 'Amount', 'Status'],
          [[r['category'] or '', r.get('sub_category') or '', r.get('date') or '', r.get('description') or '',
            r['amount'], r.get('status') or ''] for r in detail['expenses']])
    book.close()
    return stream.getvalue()


class FieldForceTeamManagerApi(http.Controller):

    @api_route('/api/v1/team/my', methods=('GET',), manager=True)
    def my_team(self, employee, start=None, end=None, root=None, **kw):
        """My Team: the team card and the people directly under ``root`` (me by default)."""
        env = request.env
        low, high = _dates(employee, start, end)
        top = _member(employee, root) if root and str(root) not in ('me', '0') else employee
        team = employee._ff_subordinates() if top == employee else top._ff_subordinates()
        direct = team.filtered(lambda p: p.parent_id == top)
        today = employee._ff_today()
        t_start, t_end = employee._ff_day_bounds(today)
        working = set()
        if 'hr.attendance' in env:
            working = {a.employee_id.id for a in env['hr.attendance'].sudo().search([
                ('employee_id', 'in', team.ids), ('check_in', '>=', t_start), ('check_in', '<', t_end),
                ('check_out', '=', False)])}
        start_dt, end_dt = employee._ff_day_bounds(low)[0], employee._ff_day_bounds(high)[1]
        visits = {}
        if 'ff.visit' in env:
            visits = {r[0].id: r[1] for r in env['ff.visit'].sudo()._read_group(
                [('employee_id', 'in', team.ids), ('check_in_at', '>=', start_dt), ('check_in_at', '<', end_dt)],
                ['employee_id'], ['__count'])}
        bottles = {p.id: _bottles(env, p, low, high)['bottles'] for p in team}

        def person_row(person):
            below = person._ff_subordinates()
            return {
                'id': person.id, 'name': person.name,
                'job': person.job_title or person.ff_designation_id.name or None,
                'working': person.id in working,
                'visits': visits.get(person.id, 0), 'bottles': bottles.get(person.id, 0),
                'team_count': len(below),
            }

        from .receivables import overdue_block
        overdue = overdue_block(employee)
        return ok({
            'from': low.isoformat(), 'to': high.isoformat(),
            'currency': employee.company_id.currency_id.name,
            'manager': dict(person_row(top), job=top.job_title or top.ff_designation_id.name or None),
            'team': len(team), 'working': len([p for p in team if p.id in working]),
            'visits': sum(visits.get(p.id, 0) for p in team),
            'bottles': sum(bottles.values()), 'overdue': overdue['total'],
            'people': [person_row(p) for p in direct.sorted('name')],
        })

    @api_route('/api/v1/team/beat-plan', methods=('GET',), manager=True)
    def beat_plan(self, employee, start=None, end=None, member=None, **kw):
        """Team Beat Plan: totals, each person's visits done and planned, and one person's outlets."""
        env = request.env
        low, high = _dates(employee, start, end)
        if not start and not end:
            low = high = employee._ff_today()
        team = employee._ff_subordinates()
        picked = _member(employee, member) if member and str(member) not in ('all', '0') else None
        scope = picked or team
        lines = env['ff.route.plan.customer'].sudo().search([
            ('day_id.employee_id', 'in', scope.ids), ('day_id.date', '>=', low), ('day_id.date', '<=', high),
            ('selected', '=', True)]) if 'ff.route.plan.customer' in env else env['res.partner']
        cancelled_of = lambda l: 'status' in l._fields and l.status == 'cancelled'  # noqa: E731

        def totals(rows):
            planned = len(rows)
            visited = len(rows.filtered(lambda l: l.status == 'visited' if 'status' in l._fields else l.visit_id)) if rows else 0
            cancelled = len([l for l in rows if cancelled_of(l)]) if rows else 0
            pending = max(planned - visited - cancelled, 0)
            return {'planned': planned, 'visited': visited, 'pending': pending, 'cancelled': cancelled}

        people = []
        for person in scope.sorted('name'):
            mine = lines.filtered(lambda l, p=person: l.day_id.employee_id == p)
            t = totals(mine)
            people.append(dict(t, employee=ref(person), job=person.job_title or None,
                               territory=', '.join(sorted({l.day_id.beat_id.name for l in mine if l.day_id.beat_id})) or None))
        # The team's outlets, not only one person's: the boxes on the Beat Plan Summary open their lists from these.
        outlets = []
        for line in lines.sorted(lambda l: (l.day_id.date, l.sequence if 'sequence' in l._fields else 0))[:2000]:
            status = 'visited' if line.visit_id else ('cancelled' if cancelled_of(line) else 'pending')
            outlets.append({'outlet': ref(line.partner_id), 'status': status, 'date': line.day_id.date.isoformat(),
                            'employee': ref(line.day_id.employee_id),
                            'beat': line.day_id.beat_id.name or None,
                            'visited_at': to_iso(line.visit_id.check_in_at) if line.visit_id else None})
        return ok({
            'from': low.isoformat(), 'to': high.isoformat(),
            'summary': totals(lines), 'people': people, 'outlets': outlets,
            'members': [ref(p) for p in team.sorted('name')],
        })

    @api_route('/api/v1/team/employee-report', methods=('GET',), manager=True)
    def employee_report(self, employee, member=None, start=None, end=None, **kw):
        low, high = _dates(employee, start, end)
        person = _member(employee, member) if member else employee
        return ok(_report_data(request.env, employee, person, low, high))

    @api_route('/api/v1/team/employee-report/export', methods=('POST',), manager=True)
    def employee_report_export(self, employee, **kw):
        try:
            from odoo.addons.ff_app_reports.controllers.reports import LINK_SECONDS, _sign
        except ImportError:
            raise ApiError('Downloads need the app reports module.', 400, 'invalid')
        from .common import body
        data = body()
        low, high = _dates(employee, data.get('start'), data.get('end'))
        person = _member(employee, data.get('member')) if data.get('member') else employee
        token = _sign({'e': employee.id, 'tm': person.id, 's': low.isoformat(), 'n': high.isoformat(),
                       'f': 'pdf' if str(data.get('format')).lower() == 'pdf' else 'excel',
                       'sec': 'outlets' if data.get('section') == 'outlets' else None,
                       'x': int(clock.time()) + LINK_SECONDS})
        return ok({'path': '/api/v1/team/employee-report/download?t=%s' % token, 'expires_in': LINK_SECONDS})

    @http.route('/api/v1/team/employee-report/download', type='http', auth='public', methods=['GET'],
                csrf=False, save_session=False)
    def employee_report_download(self, t=None, **kw):
        from odoo.addons.ff_app_reports.controllers.reports import _unsign
        payload = _unsign(t)
        if not payload or 'tm' not in payload:
            return request.make_response('This download link has expired. Export again from the app.',
                                         headers=[('Content-Type', 'text/plain; charset=utf-8')], status=410)
        env = request.env
        viewer = env['hr.employee'].sudo().browse(payload['e']).exists()
        person = env['hr.employee'].sudo().browse(payload['tm']).exists()
        if not viewer or not person:
            return request.not_found()
        data = _report_data(env, viewer, person, fields.Date.to_date(payload['s']), fields.Date.to_date(payload['n']))
        base = 'Employee_report_%s_%s' % (person.name.replace(' ', '_'), payload['s'])
        outlets_only = payload.get('sec') == 'outlets'
        if outlets_only:
            base = 'Onboarded_outlets_%s_%s' % (person.name.replace(' ', '_'), payload['s'])
        if payload.get('f') == 'pdf':
            try:
                page = _outlets_html(data) if outlets_only else _report_html(data)
                content = env['ir.actions.report'].sudo()._run_wkhtmltopdf([page])
            except Exception as error:  # noqa: BLE001 - the server may have no PDF engine
                return request.make_response('A PDF cannot be made on this server (%s).' % error, status=400,
                                             headers=[('Content-Type', 'text/plain; charset=utf-8')])
            mime, filename = 'application/pdf', base + '.pdf'
        else:
            content = _outlets_xlsx(data) if outlets_only else _report_xlsx(data)
            mime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
            filename = base + '.xlsx'
        return request.make_response(content, headers=[
            ('Content-Type', mime),
            ('Content-Disposition', 'attachment; filename="%s"' % filename),
            ('Content-Length', str(len(content))),
        ])
