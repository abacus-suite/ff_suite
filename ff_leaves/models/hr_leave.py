"""Time off, seen from the field app.

Odoo already models leave properly - types, allocations, approval steps - so the
app asks it questions rather than keeping its own version of the truth.
"""
from odoo import SUPERUSER_ID, api, fields, models
from odoo.exceptions import AccessError, UserError, ValidationError

from odoo.addons.ff_base.tools import to_iso

APP_STATES = {
    'draft': 'Draft',
    'confirm': 'Waiting approval',
    'refuse': 'Refused',
    'validate1': 'Second approval',
    'validate': 'Approved',
    'cancel': 'Cancelled',
}


VALIDATION_LABELS = {
    'no_validation': 'No approval needed',
    'hr': 'Approved by the Time Off officer',
    'manager': "Approved by the employee's manager",
    'both': 'Manager, then Time Off officer',
}


class HrLeaveType(models.Model):
    _inherit = 'hr.leave.type'

    ff_show_in_app = fields.Boolean(
        string='Request from Field Force App', default=False,
        help='Only types with this ticked are shown in the Field Force app. '
             'Types left unticked are hidden in the app.')


class HrLeave(models.Model):
    _inherit = 'hr.leave'

    def _has_supporting_attachment(self):
        self.ensure_one()
        if 'supported_attachment_ids' in self._fields and self.supported_attachment_ids:
            return True
        if 'attachment_ids' in self._fields and self.attachment_ids:
            return True
        if self.message_main_attachment_id:
            return True
        if self.id:
            count = self.env['ir.attachment'].sudo().search_count([
                ('res_model', '=', 'hr.leave'),
                ('res_id', '=', self.id),
            ])
            if count > 0:
                return True
        return False

    def _check_sick_leave_attachment_mandatory(self):
        if self.env.context.get('ff_certificate_coming'):
            return  # the app's certificate is attached right after the request is saved
        for leave in self:
            if leave.state in ('cancel', 'refuse'):
                continue
            is_sick = 'sick' in (leave.holiday_status_id.name or '').lower()
            if is_sick and leave.number_of_days >= 2.0:
                if not leave._has_supporting_attachment():
                    raise ValidationError(self.env._(
                        'An attachment is mandatory for Sick Leave of 2 days or more. '
                        'Please attach a supporting medical certificate or document.'
                    ))

    @api.constrains('holiday_status_id', 'number_of_days', 'supported_attachment_ids', 'state')
    def _constrains_sick_leave_attachment(self):
        self._check_sick_leave_attachment_mandatory()

    def action_approve(self, *args, **kwargs):
        self._check_sick_leave_attachment_mandatory()
        return super().action_approve(*args, **kwargs)

    def action_validate(self):
        self._check_sick_leave_attachment_mandatory()
        return super().action_validate()

    def _ff_hour(self, name):
        """The start or end time of a request made by the hour, or None (the field differs between versions)."""
        if name not in self._fields or not getattr(self, 'request_unit_hours', False):
            return None
        try:
            return float(self[name]) if self[name] else None
        except (TypeError, ValueError):
            return None

    def ff_app_payload(self):
        self.ensure_one()
        return {
            'id': self.id,
            'type': {'id': self.holiday_status_id.id, 'name': self.holiday_status_id.name},
            'from': self.request_date_from and self.request_date_from.isoformat(),
            'to': self.request_date_to and self.request_date_to.isoformat(),
            'days': self.number_of_days,
            'hours': round(self.number_of_hours or 0.0, 2) if 'number_of_hours' in self._fields else None,
            'hour_from': self._ff_hour('request_hour_from'),
            'hour_to': self._ff_hour('request_hour_to'),
            'half_day': self.request_unit_half,
            'half_day_period': (self.request_date_from_period or None)
            if self.request_unit_half and 'request_date_from_period' in self._fields else None,
            'state': self.state,
            'state_label': APP_STATES.get(self.state, self.state),
            'reason': self.private_name or self.name or '',
            'employee': {'id': self.employee_id.id, 'name': self.employee_id.name},
            'can_cancel': self.state in ('draft', 'confirm'),
            'requested_on': to_iso(self.create_date) if self.create_date else None,
            'approval': self._ff_approval_payload(),
        }

    def _ff_approval_payload(self):
        """How this request gets approved; the approval chain module adds its steps."""
        self.ensure_one()
        kind = self.holiday_status_id.leave_validation_type if 'leave_validation_type' in self.holiday_status_id._fields else ''
        steps = []
        if kind in ('manager', 'both'):
            # Whoever the request was sent to in the app, else the Time Off approver.
            manager = self.employee_id.sudo()._ff_approvers_for('leave')
            if not manager and 'leave_manager_id' in self.employee_id._fields:
                manager = self.employee_id.sudo().leave_manager_id
            steps.append({'name': 'Manager', 'approver': ', '.join(manager.mapped('name')) if manager else 'Manager',
                          'state': 'done' if self.state in ('validate1', 'validate') else
                          'rejected' if self.state == 'refuse' else 'pending'})
        if kind in ('hr', 'both'):
            steps.append({'name': 'Time Off officer', 'approver': 'HR',
                          'state': 'done' if self.state == 'validate' else
                          'rejected' if self.state == 'refuse' else
                          'waiting' if kind == 'both' and self.state == 'confirm' else 'pending'})
        return {'source': 'odoo', 'label': VALIDATION_LABELS.get(kind, ''), 'steps': steps}

    # ------------------------------------------------------------------
    @api.model
    def _ff_app_types(self, employee):
        """Types offered in the app: only the ticked ones."""
        Type = self.env['hr.leave.type'].sudo().with_context(
            employee_id=employee.id, default_employee_id=employee.id)
        domain = [('company_id', 'in', (False, employee.company_id.id))]
        if 'active' in Type._fields:
            domain.append(('active', '=', True))
        return Type.search(domain + [('ff_show_in_app', '=', True)])

    @api.model
    def ff_types_for(self, employee):
        """Leave types this employee may ask for, with allocated, used, pending and what is left."""
        rows = []
        Leave = self.sudo()
        year_start = fields.Date.context_today(self).replace(month=1, day=1)
        for leave_type in self._ff_app_types(employee):
            def number(name):
                return round(float(getattr(leave_type, name, 0.0) or 0.0), 2) if name in leave_type._fields else 0.0
            taken = Leave.search([('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                                  ('state', '=', 'validate'), ('request_date_from', '>=', year_start)])
            pending = Leave.search([('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                                    ('state', 'in', ('confirm', 'validate1'))])
            requires = leave_type.requires_allocation in ('yes', True)
            allocated = number('max_leaves')
            used = number('leaves_taken') if 'leaves_taken' in leave_type._fields else round(sum(taken.mapped('number_of_days')), 2)
            pending_days = round(sum(pending.mapped('number_of_days')), 2)
            remaining = number('virtual_remaining_leaves')
            if requires and leave_type.request_unit != 'hour' and 'hr.leave.allocation' in self.env:
                # What was given counts from the day it is given: an allocation that starts later is still allocated
                # (the balance to ask from begins at its start date).
                today = fields.Date.context_today(self)
                given_days = self.env['hr.leave.allocation'].sudo().search([
                    ('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                    ('state', '=', 'validate'), '|', ('date_to', '=', False), ('date_to', '>=', today)])
                allocated = round(sum(given_days.mapped('number_of_days')), 2)
            if leave_type.request_unit == 'hour':
                # Asked for by the hour: the balance is in hours too (what was given, used, waiting, left).
                per_day = employee.sudo().resource_calendar_id.hours_per_day or 8.0
                given = sum(a.number_of_days * per_day for a in self.env['hr.leave.allocation'].sudo().search([
                    ('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                    ('state', '=', 'validate')])) if 'hr.leave.allocation' in self.env else 0.0
                allocated = round(given, 2)
                # What can be asked for now: only allocations that have started (and not ended).
                today = fields.Date.context_today(self)
                started = sum(a.number_of_days * per_day for a in self.env['hr.leave.allocation'].sudo().search([
                    ('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                    ('state', '=', 'validate'), ('date_from', '<=', today),
                    '|', ('date_to', '=', False), ('date_to', '>=', today)])) if 'hr.leave.allocation' in self.env else 0.0
                used = round(sum(Leave.search([
                    ('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                    ('state', '=', 'validate')]).mapped('number_of_hours')), 2)
                pending_days = round(sum(pending.mapped('number_of_hours')), 2)
                remaining = round(max(allocated - used - pending_days, 0.0), 2)
            available_from = None
            if requires and 'hr.leave.allocation' in self.env:
                # An allocation that starts later is still part of the balance: it is only that nothing can be taken
                # before its start date. Say when it starts when nothing has started yet.
                Alloc = self.env['hr.leave.allocation'].sudo()
                base = [('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                        ('state', '=', 'validate')]
                today = fields.Date.context_today(self)
                started_now = Alloc.search_count(base + [('date_from', '<=', today), '|', ('date_to', '=', False),
                                                         ('date_to', '>=', today)])
                if not started_now:
                    upcoming = Alloc.search(base + [('date_from', '>', today)], order='date_from', limit=1)
                    if upcoming:
                        available_from = upcoming.date_from.isoformat()
                        if leave_type.request_unit != 'hour':
                            remaining = round(max(allocated - used - pending_days, 0.0), 2)
            # How long the balance is valid: from the first day of its allocations to the last (none: no end date).
            valid_from = valid_to = None
            if requires and 'hr.leave.allocation' in self.env:
                live = self.env['hr.leave.allocation'].sudo().search([
                    ('employee_id', '=', employee.id), ('holiday_status_id', '=', leave_type.id),
                    ('state', '=', 'validate'), '|', ('date_to', '=', False),
                    ('date_to', '>=', fields.Date.context_today(self))])
                starts = [d for d in live.mapped('date_from') if d]
                ends = live.mapped('date_to')
                valid_from = min(starts).isoformat() if starts else None
                valid_to = None if (not ends or any(not d for d in ends)) else max(ends).isoformat()
            rows.append({
                'id': leave_type.id,
                'name': leave_type.name,
                'valid_from': valid_from,
                'valid_to': valid_to,
                'requires_allocation': requires,
                'allocated': allocated if requires else None,
                'used': used,
                'used_this_year': round(sum(taken.mapped('number_of_days')), 2),
                'pending': pending_days,
                'remaining': remaining if requires else None,
                'unit': leave_type.request_unit,
                # When the next allocation begins, for a balance that is still waiting to start.
                'available_from': available_from,
                'colour': leave_type.color or 0,
                'approval': VALIDATION_LABELS.get(getattr(leave_type, 'leave_validation_type', ''), ''),
                'can_request': (not requires) or remaining > 0,
            })
        return rows

    @api.model
    def ff_allocations_for(self, employee):
        """Days given to this employee per type, with the period they cover."""
        if 'hr.leave.allocation' not in self.env:
            return []
        Allocation = self.env['hr.leave.allocation'].sudo()
        allowed = self._ff_app_types(employee)
        allocations = Allocation.search([('employee_id', '=', employee.id), ('state', '=', 'validate'),
                                         ('holiday_status_id', 'in', allowed.ids)], order='date_from desc')
        def amount(allocation):
            # A type asked for by the hour is given in hours: 45 hours is not 45 days.
            if allocation.holiday_status_id.request_unit == 'hour':
                hours = getattr(allocation, 'number_of_hours_display', None)
                if not hours:
                    per_day = allocation.employee_id.sudo().resource_calendar_id.hours_per_day or 8.0
                    hours = (allocation.number_of_days or 0.0) * per_day
                return round(hours, 2)
            return round(allocation.number_of_days or 0.0, 2)

        return [{
            'id': allocation.id,
            'type': {'id': allocation.holiday_status_id.id, 'name': allocation.holiday_status_id.name},
            'unit': allocation.holiday_status_id.request_unit,
            'days': amount(allocation),
            'used': round(getattr(allocation, 'leaves_taken', 0.0) or 0.0, 2) if 'leaves_taken' in allocation._fields else None,
            'from': allocation.date_from.isoformat() if allocation.date_from else None,
            'to': allocation.date_to.isoformat() if allocation.date_to else None,
            'name': allocation.name or '',
            'kind': allocation.allocation_type if 'allocation_type' in allocation._fields else 'regular',
        } for allocation in allocations]

    @api.model
    def ff_my_leaves(self, employee, limit=50):
        leaves = self.sudo().search([('employee_id', '=', employee.id)],
                                    order='request_date_from desc', limit=limit)
        return [leave.ff_app_payload() for leave in leaves]

    @api.model
    def ff_request_from_app(self, employee, data):
        """Raise a leave request for this employee, as that employee."""
        leave_type = self.env['hr.leave.type'].sudo().browse(int(data.get('type_id') or 0)).exists()
        if not leave_type:
            raise UserError(self.env._('Choose a leave type.'))
        if leave_type not in self._ff_app_types(employee):
            raise UserError(self.env._('%s cannot be requested from the app.', leave_type.name))
        date_from = fields.Date.to_date(data.get('from'))
        date_to = fields.Date.to_date(data.get('to')) or date_from
        if not date_from:
            raise UserError(self.env._('Choose the days you are asking for.'))
        if date_to < date_from:
            date_from, date_to = date_to, date_from
        values = {
            'holiday_status_id': leave_type.id,
            'employee_id': employee.id,
            'request_date_from': date_from,
            'request_date_to': date_to,
            'name': (data.get('reason') or '').strip() or self.env._('Requested from the app'),
        }
        if leave_type.request_unit == 'hour' and data.get('hour_from') is not None:
            # By the hour: one day, from a time to a time.
            try:
                hour_from, hour_to = float(data['hour_from']), float(data['hour_to'])
            except (TypeError, ValueError, KeyError):
                raise UserError(self.env._('Choose the time you are asking for.'))
            if hour_to <= hour_from:
                raise UserError(self.env._('The end time must be after the start time.'))
            kind = self._fields['request_hour_from'].type
            convert = (lambda v: '%g' % v) if kind == 'selection' else float
            values.update({'request_unit_hours': True, 'request_date_to': date_from,
                           'request_hour_from': convert(hour_from), 'request_hour_to': convert(hour_to)})
        elif data.get('half_day'):
            values.update({'request_unit_half': True, 'request_date_to': date_from})
            if 'request_date_from_period' in self._fields:
                values['request_date_from_period'] = 'pm' if data.get('half_day_period') == 'pm' else 'am'
        self._ff_refuse_clash(employee, date_from, date_to, values)
        certificate = data.get('medical_certificate')
        if not isinstance(certificate, str) or not certificate.strip():
            certificate = None
        elif certificate.startswith('data:') and ',' in certificate:
            certificate = certificate.split(',', 1)[1]
        leave = self.sudo().with_context(
            mail_create_nosubscribe=True, leave_skip_date_check=True,
            ff_certificate_coming=bool(certificate)).create(values)
        if certificate:
            self.env['ir.attachment'].sudo().create({
                'name': 'medical_certificate.jpg', 'datas': certificate, 'res_model': 'hr.leave',
                'res_id': leave.id, 'mimetype': 'image/jpeg'})
            leave = leave.with_context(ff_certificate_coming=False)
        # Days nobody works (week offs, public holidays) cannot be asked for: Odoo counts them as nothing, and
        # then refuses to approve such a request. Raising here saves nothing.
        hours = leave.number_of_hours if 'number_of_hours' in leave._fields else 0.0
        if not leave.number_of_days and not hours:
            if date_from == date_to:
                raise UserError(self.env._(
                    '%s is not a working day for you (week off or holiday). Choose a working day.',
                    date_from.strftime('%d %b %Y')))
            raise UserError(self.env._(
                'There is no working day between %(from_date)s and %(to_date)s (week offs or holidays). Choose other days.',
                from_date=date_from.strftime('%d %b %Y'), to_date=date_to.strftime('%d %b %Y')))
        manager = employee._ff_approvers_for('leave') or (getattr(employee, 'leave_manager_id', False) and employee.leave_manager_id.sudo().employee_id)
        # A request Odoo approved at once (a type that needs no approval) asks nobody.
        if leave.state == 'confirm' and manager and 'ff.notification' in self.env:
            self.env['ff.notification'].sudo().ff_push(
                title=self.env._('Leave to Approve'),
                body=self.env._('%(employee)s requested leave (%(from_date)s to %(to_date)s).',
                                employee=employee.name,
                                from_date=date_from,
                                to_date=date_to),
                kind='approval',
                employee=manager,
                record=leave,
            )
        return leave

    @api.model
    def _ff_refuse_clash(self, employee, date_from, date_to, values):
        """A day that is already asked for or approved cannot be asked for again: only a request by the hour that
        falls in other hours of the same day, or the other half of a half day, may share it."""
        old_ones = self.sudo().search([
            ('employee_id', '=', employee.id), ('state', 'in', ('confirm', 'validate1', 'validate')),
            ('request_date_from', '<=', date_to), ('request_date_to', '>=', date_from)])
        hourly = bool(values.get('request_unit_hours'))
        half = bool(values.get('request_unit_half'))
        for old in old_ones:
            if hourly and getattr(old, 'request_unit_hours', False):
                new_from, new_to = float(values['request_hour_from']), float(values['request_hour_to'])
                old_from, old_to = old._ff_hour('request_hour_from'), old._ff_hour('request_hour_to')
                if old_from is not None and old_to is not None and (new_to <= old_from or new_from >= old_to):
                    continue
            if half and getattr(old, 'request_unit_half', False):
                if 'request_date_from_period' in self._fields and                         old.request_date_from_period != values.get('request_date_from_period'):
                    continue
            raise UserError(self.env._(
                'You already have %(type)s on %(day)s (%(state)s). A day that is asked for or approved cannot be '
                'asked for again.',
                type=old.holiday_status_id.name, day=old.request_date_from, state=APP_STATES.get(old.state, old.state)))

    @api.model
    def ff_team_balances(self, employee):
        """Each person in my team: totals per type, who is off now and what is waiting."""
        team = employee._ff_subordinates().sorted('name')
        today = fields.Date.context_today(self)
        rows = []
        for member in team:
            types = self.ff_types_for(member)
            current = self.sudo().search([('employee_id', '=', member.id), ('state', '=', 'validate'),
                                          ('request_date_from', '<=', today), ('request_date_to', '>=', today)], limit=1)
            upcoming = self.sudo().search([('employee_id', '=', member.id), ('state', 'in', ('confirm', 'validate1', 'validate')),
                                           ('request_date_from', '>', today)], order='request_date_from', limit=3)
            rows.append({
                'employee': {'id': member.id, 'name': member.name, 'code': member.ff_employee_code or None,
                             'job': member.job_title or None},
                'allocated': round(sum(t['allocated'] or 0 for t in types if t['unit'] != 'hour'), 2),
                'used': round(sum(t['used'] or 0 for t in types if t['unit'] != 'hour'), 2),
                'pending': round(sum(t['pending'] or 0 for t in types if t['unit'] != 'hour'), 2),
                'remaining': round(sum(t['remaining'] or 0 for t in types
                                       if t['requires_allocation'] and t['unit'] != 'hour'), 2),
                'types': types,
                'on_leave_today': current.ff_app_payload() if current else None,
                'upcoming': [leave.ff_app_payload() for leave in upcoming],
            })
        return rows

    @api.model
    def ff_calendar(self, employee, start, end, member=None):
        """Approved and waiting leave of me and my team between two dates."""
        people = employee | employee._ff_subordinates()
        if member not in (None, '', 'team', 'me'):
            people = people.filtered(lambda p: p.id == int(member))
        elif member == 'me':
            people = employee
        leaves = self.sudo().search([
            ('employee_id', 'in', people.ids), ('state', 'in', ('confirm', 'validate1', 'validate')),
            ('request_date_from', '<=', end), ('request_date_to', '>=', start),
        ], order='request_date_from')
        return [leave.ff_app_payload() for leave in leaves]

    @api.model
    def ff_check_overlap(self, employee, date_from, date_to):
        """What a leave would clash with: planned route days and other leave."""
        warnings = []
        if 'ff.beat.plan' in self.env:
            days = self.env['ff.beat.plan'].sudo().search([
                ('employee_id', '=', employee.id), ('date', '>=', date_from), ('date', '<=', date_to)], order='date')
            for day in days:
                customers = len(day.customer_line_ids.filtered(lambda l: l.selected and not l.visit_id))
                warnings.append({'kind': 'beat_plan', 'date': day.date.isoformat(),
                                 'message': '%s: %s planned (%d customers)' % (
                                     day.date.isoformat(), day.beat_id.display_name, customers)})
        if 'ff.task' in self.env:
            for task in self.env['ff.task'].sudo().search([
                    ('employee_id', '=', employee.id), ('state', 'in', ('todo', 'in_progress')),
                    ('date_deadline', '>=', date_from), ('date_deadline', '<=', date_to)]):
                warnings.append({'kind': 'task', 'date': task.date_deadline.isoformat(),
                                 'message': 'Task due %s: %s' % (task.date_deadline.isoformat(), task.name)})
        clash = self.sudo().search([
            ('employee_id', '=', employee.id), ('state', 'in', ('confirm', 'validate1', 'validate')),
            ('request_date_from', '<=', date_to), ('request_date_to', '>=', date_from)], limit=1)
        if clash:
            warnings.append({'kind': 'leave', 'date': clash.request_date_from.isoformat(),
                             'message': 'You already have %s on these days (%s)' % (
                                 clash.holiday_status_id.name, APP_STATES.get(clash.state, clash.state))})
        return warnings

    @api.model
    def ff_to_approve(self, employee):
        """What this manager has waiting, inside their data access."""
        team = employee._ff_approval_scope('leave')
        # The manager first: a request that has their approval is no longer theirs; it waits for HR.
        leaves = self.sudo().search([
            ('employee_id', 'in', team.ids), ('state', '=', 'confirm'),
        ], order='request_date_from') if team else self.browse()
        leaves |= self._ff_waiting_as_leave_approver(employee)
        if self._ff_is_hr_approver(employee):
            # HR see a request only after the manager approved it.
            leaves |= self.sudo().search([('state', '=', 'validate1'),
                                          ('employee_id.company_id', '=', employee.company_id.id)],
                                         order='request_date_from')
        rows = [leave.ff_app_payload() for leave in leaves]
        # Approved leaves the employee wants cancelled, waiting for this person.
        if 'ff.leave.cancel' in self.env:
            try:
                with self.env.cr.savepoint():
                    for cancel in self.env['ff.leave.cancel'].sudo().search([('state', 'in', ('manager', 'hr'))]):
                        if cancel._ff_awaits(employee):
                            payload = cancel.leave_id.ff_app_payload()
                            payload.update({'cancel_request': True, 'state_label': 'Cancellation requested',
                                            'reason': cancel.reason or payload.get('reason')})
                            rows.append(payload)
            except Exception:  # noqa: BLE001 - never let the cancellations hide the leaves to approve
                pass
        return rows

    @api.model
    def _ff_waiting_as_leave_approver(self, employee):
        """Requests of people with no manager to send them to, whose Time Off approver is this person: they are the
        one notified, so the request is theirs to decide."""
        user = employee.sudo().user_id
        Employee = self.env['hr.employee'].sudo()
        if not user or 'leave_manager_id' not in Employee._fields:
            return self.browse()
        people = Employee.search([('leave_manager_id', '=', user.id), ('id', '!=', employee.id)]).filtered(
            lambda p: not p._ff_approvers_for('leave'))
        if not people:
            return self.browse()
        return self.sudo().search([('employee_id', 'in', people.ids), ('state', '=', 'confirm')],
                                  order='request_date_from')

    @api.model
    def _ff_is_hr_approver(self, employee):
        user = employee.sudo().user_id
        return bool(user and (user.has_group('hr_holidays.group_hr_holidays_user')
                              or user.has_group('ff_base.group_ff_admin')))

    def ff_decide_as(self, employee, approve, reason=''):
        """Approve or refuse, with the manager's own rights checked first."""
        self.ensure_one()
        # Second approval: HR confirm what the manager approved. Before that, only the employee's manager decides.
        second = self.state == 'validate1'
        if second:
            if not self._ff_is_hr_approver(employee):
                raise AccessError(self.env._('The manager approved this request; HR give the final approval.'))
        elif self.employee_id not in employee._ff_approval_scope('leave') \
                and self.sudo() not in self._ff_waiting_as_leave_approver(employee):
            raise AccessError(self.env._('This request is not yours to decide.'))
        # Who may decide was checked above; Odoo's own approval is applied by the system (the app has no Odoo user,
        # and Odoo refuses the second approval to anybody but an officer).
        leave = self.with_user(SUPERUSER_ID)
        if approve and second:
            leave.action_approve()
        elif approve:
            # check_state=False: Odoo goes by the leave type ("both" stops at the first approval and waits for HR).
            # Left to the system user's rights it would give both approvals at once.
            leave.action_approve(check_state=False)
        else:
            leave.action_refuse()
            if reason:
                leave.message_post(body=reason)
        if 'ff.notification' in self.env and self.employee_id:
            title = self.env._('Leave Request Approved') if approve else self.env._('Leave Request Refused')
            body = self.env._('Your leave request (%(from_date)s to %(to_date)s) was %(status)s by %(manager)s.%(note)s',
                              from_date=self.request_date_from, to_date=self.request_date_to,
                              # A first approval is not the final one while HR have yet to decide.
                              status=(self.env._('approved (HR approval pending)') if leave.state == 'validate1'
                                      else self.env._('approved')) if approve else self.env._('refused'),
                              manager=employee.name,
                              note=(': ' + reason) if reason else '')
            self.env['ff.notification'].sudo().ff_push(
                title=title, body=body, kind='decision',
                employee=self.employee_id, record=self
            )
        return leave

    def ff_cancel_as(self, employee):
        self.ensure_one()
        if self.employee_id != employee:
            raise AccessError(self.env._('This request is not yours.'))
        if self.state not in ('draft', 'confirm'):
            raise UserError(self.env._('An approved request cannot be withdrawn from the app.'))
        leave = self.sudo()
        # Its approval steps are closed first, so nothing is left waiting (or answered) for a request that is gone.
        if 'approval_line_ids' in leave._fields:
            leave.approval_line_ids.filtered(lambda line: line.state == 'pending').write({'state': 'skipped'})
        try:
            with self.env.cr.savepoint():
                leave.unlink()
        except (UserError, AccessError):
            # Odoo would not delete it: cancel it, which never approves anything.
            leave.with_context(ff_chain_finished=True).write({'state': 'cancel'})
        return True
