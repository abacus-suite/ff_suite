"""Small pieces the Manager Mode endpoints share: the latest phone number, merchandisers and the work alerts."""
from datetime import timedelta

from odoo.http import request


def latest_phone(employee):
    """The number to call an employee on: the newest one on record, mobile before the desk phone, then the user's."""
    employee = employee.sudo()
    partner = employee.user_id.partner_id if employee.user_id else False
    for number in (employee.mobile_phone, employee.work_phone, partner.phone if partner else False,
                   partner.mobile if partner and 'mobile' in partner._fields else False):
        if number and str(number).strip():
            return str(number).strip()
    return None


def is_merchandiser(employee):
    """A merchandiser is told by the job title (there is no separate role)."""
    employee = employee.sudo()
    title = ' '.join(filter(None, [employee.job_title, employee.ff_designation_id.name if 'ff_designation_id' in employee._fields
                                   and employee.ff_designation_id else '', employee.job_id.name if employee.job_id else '']))
    return 'merchandiser' in title.lower()


def has_table(env, model):
    """The model is loaded and its table exists (the table appears only once the module is upgraded)."""
    from odoo.tools.sql import table_exists
    return model in env and table_exists(env.cr, env[model]._table)


def reviewed_ids(env, employee, res_model, section=None):
    """The documents this manager marked reviewed (empty until the review model is installed by the module upgrade)."""
    if not has_table(env, 'ff.approval.review'):
        return set()
    return env['ff.approval.review'].ff_reviewed_ids(employee, res_model, section)


def mark_reviewed(env, employee, res_model, res_id, section=None):
    if not has_table(env, 'ff.approval.review'):
        from odoo.exceptions import UserError
        raise UserError(env._('Upgrade the Field Force Mobile API module on the server to record reviews.'))
    return env['ff.approval.review'].ff_mark(employee, res_model, res_id, section)


def work_alerts(env, employee, team, today):
    """What needs a manager's eye today: people who have not checked in, who are in but have no beat selected, who missed
    yesterday's check-out, and whose expenses are not sent. Each alert lists the people (names) involved."""
    rows = lambda model, domain: env[model].sudo().search(domain) if model in env else env['res.partner'].browse()  # noqa: E731
    ids = team.ids
    phones = {p.name: latest_phone(p) for p in team}
    alerts = []
    if not ids:
        return alerts

    def alert(key, title, people):
        people = sorted(set(people))
        if people:
            # ``contacts`` carries each person's number for the call button.
            alerts.append({'key': key, 'title': title, 'names': people, 'people': people, 'count': len(people),
                           'contacts': [{'name': n, 'phone': phones.get(n)} for n in people]})

    start, end = employee._ff_day_bounds(today)
    present = {a.employee_id.id for a in rows('hr.attendance', [('employee_id', 'in', ids), ('check_in', '>=', start),
                                                                 ('check_in', '<', end)])}
    on_leave = {leave.employee_id.id for leave in rows('hr.leave', [
        ('employee_id', 'in', ids), ('state', '=', 'validate'), ('request_date_from', '<=', today),
        ('request_date_to', '>=', today)])}
    # Not checked in: nobody on approved leave, and nobody who is in.
    alert('not_punched_in', 'Not checked in yet', [p.name for p in team if p.id not in present and p.id not in on_leave])
    # Checked in but no beat chosen for today.
    selected = {line.day_id.employee_id.id for line in rows('ff.route.plan.customer', [
        ('day_id.employee_id', 'in', ids), ('day_id.date', '=', today), ('selected', '=', True)])}
    alert('beat_not_selected', 'Beat not selected today', [p.name for p in team if p.id in present and p.id not in selected])
    y_start, y_end = employee._ff_day_bounds(today - timedelta(days=1))
    alert('missed_checkout', 'Missed check-out yesterday', [a.employee_id.name for a in rows('hr.attendance', [
        ('employee_id', 'in', ids), ('check_in', '>=', y_start), ('check_in', '<', y_end), ('check_out', '=', False)])])
    alert('expenses_not_sent', 'Expenses not sent (Mon 10 am)', [c.employee_id.name for c in rows('ff.expense.claim', [
        ('employee_id', 'in', ids), ('state', '=', 'draft')])])
    return alerts
