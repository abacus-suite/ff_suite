from datetime import timedelta

from odoo import api, fields, models
from odoo.exceptions import AccessError, UserError, ValidationError

REASONS = [
    ('battery', 'Phone battery died'),
    ('network', 'No network'),
    ('forgot', 'Forgot to punch'),
    ('field_duty', 'Field duty / outstation'),
    ('other', 'Other'),
]


class FfRegularisation(models.Model):
    _name = 'ff.regularisation'
    _description = 'Attendance Regularisation Request'
    _inherit = ['mail.thread', 'mail.activity.mixin']
    _order = 'date desc, id desc'

    employee_id = fields.Many2one(
        'hr.employee', required=True, index=True, tracking=True,
        default=lambda self: self.env.user.employee_id)
    manager_id = fields.Many2one(related='employee_id.parent_id', string='Manager')
    date = fields.Date(required=True, default=fields.Date.context_today, tracking=True)
    check_in = fields.Datetime(tracking=True)
    check_out = fields.Datetime(tracking=True)
    which = fields.Selection([('in', 'Punch in'), ('out', 'Punch out'), ('both', 'Both')], default='both',
                             string='Corrected Punch',
                             help='The app corrects one punch at a time; the other stays as it was recorded.')
    reason = fields.Selection(REASONS, required=True, default='forgot')
    note = fields.Text()
    state = fields.Selection([
        ('draft', 'Draft'),
        ('submitted', 'To Approve'),
        ('hr', 'Waiting for HR'),
        ('approved', 'Approved'),
        ('rejected', 'Rejected'),
    ], default='draft', required=True, tracking=True)
    approver_id = fields.Many2one('res.users', readonly=True, copy=False)
    decided_at = fields.Datetime(readonly=True, copy=False)
    attendance_id = fields.Many2one('hr.attendance', readonly=True, copy=False)

    @api.depends('employee_id', 'date')
    def _compute_display_name(self):
        for rec in self:
            rec.display_name = '%s - %s' % (rec.employee_id.name or '', rec.date or '')

    @api.constrains('check_in', 'check_out')
    def _check_times(self):
        for rec in self:
            if rec.which == 'in' and not rec.check_in:
                raise ValidationError(self.env._('Enter the punch-in time.'))
            if rec.which == 'out' and not rec.check_out:
                raise ValidationError(self.env._('Enter the punch-out time.'))
            if rec.which in ('both', False) and not (rec.check_in and rec.check_out):
                raise ValidationError(self.env._('Enter the punch-in and the punch-out time.'))
            if not (rec.check_in and rec.check_out):
                continue
            if rec.check_out <= rec.check_in:
                raise ValidationError(self.env._('Punch-out must be after punch-in.'))
            if rec.check_out - rec.check_in > timedelta(hours=24):
                raise ValidationError(self.env._('A regularised day cannot exceed 24 hours.'))

    def action_submit(self):
        for rec in self.filtered(lambda r: r.state == 'draft'):
            rec.state = 'submitted'
            manager_emp = rec.employee_id._ff_approvers_for('regularisation')
            manager_user = manager_emp.user_id if manager_emp else False
            for manager_user in manager_user:
                rec.sudo().activity_schedule(
                    'mail.mail_activity_data_todo', user_id=manager_user.id,
                    summary=self.env._('Approve attendance regularisation'))
            if manager_emp and 'ff.notification' in self.env:
                self.env['ff.notification'].sudo().ff_push(
                    title=self.env._('Attendance Regularisation to Approve'),
                    body=self.env._('%(employee)s requested attendance regularisation for %(date)s.',
                                    employee=rec.employee_id.name,
                                    date=rec.date),
                    kind='approval',
                    employee=manager_emp,
                    record=rec,
                )
            if not manager_emp:
                # Nobody to ask first: HR decide.
                rec._ff_to_hr()

    # -- the second step: HR ---------------------------------------------
    @api.model
    def _ff_is_hr(self, user):
        return bool(user and (user.has_group('hr_holidays.group_hr_holidays_user')
                              or user.has_group('ff_base.group_ff_admin')))

    def _ff_to_hr(self):
        self.ensure_one()
        self.sudo().write({'state': 'hr'})
        self.sudo().activity_ids.unlink()
        if 'ff.notification' not in self.env:
            return
        users = self.env['res.users'].sudo().search([('share', '=', False)]).filtered(
            lambda u: self._ff_is_hr(u) and self.employee_id.company_id in u.company_ids
            and u != self.employee_id.sudo().user_id)
        for user in users:
            self.env['ff.notification'].sudo().ff_push(
                title=self.env._('Attendance Regularisation to Approve (HR)'),
                body=self.env._('%(employee)s: the regularisation for %(date)s was approved by the manager.',
                                employee=self.employee_id.name, date=self.date),
                kind='approval', user=user, record=self)

    def _ff_check_approver(self):
        user = self.env.user
        if user.has_group('ff_base.group_ff_admin'):
            return
        approver = user.employee_id
        for rec in self:
            if not approver or not approver._ff_is_manager_of(rec.employee_id, 'regularisation'):
                raise AccessError(self.env._("Only the employee's manager can decide on this request."))

    def _ff_check_step(self):
        """The manager decides a submitted request; HR decide one the manager approved."""
        for rec in self:
            if rec.state == 'submitted':
                rec._ff_check_approver()
            elif rec.state == 'hr':
                if not self._ff_is_hr(self.env.user) or rec.employee_id.sudo().user_id == self.env.user \
                        and not self.env.user.has_group('ff_base.group_ff_admin'):
                    raise AccessError(self.env._('The manager approved this request; HR give the final approval.'))
            else:
                raise UserError(self.env._('Only requests waiting for an approval can be decided.'))

    def _ff_finish(self, approve, user_id):
        self.ensure_one()
        if approve:
            self._ff_apply()
        self.write({'state': 'approved' if approve else 'rejected', 'approver_id': user_id,
                    'decided_at': fields.Datetime.now()})
        self.sudo().activity_ids.unlink()
        if 'ff.notification' in self.env and self.employee_id:
            self.env['ff.notification'].sudo().ff_push(
                title=self.env._('Regularisation Approved') if approve else self.env._('Regularisation Rejected'),
                body=self.env._('Your attendance regularisation for %(date)s was %(status)s.', date=self.date,
                                status=self.env._('approved') if approve else self.env._('rejected')),
                kind='decision', employee=self.employee_id, record=self)

    def action_approve(self):
        self._ff_check_step()
        for rec in self:
            if rec.state == 'submitted':
                rec._ff_to_hr()
            else:
                rec._ff_finish(True, self.env.uid)

    def action_reject(self):
        self._ff_check_step()
        for rec in self:
            rec._ff_finish(False, self.env.uid)

    def _ff_decide_as(self, employee, approve):
        """Approve or reject from the mobile app on behalf of ``employee``."""
        self.ensure_one()
        rec = self.sudo()
        if rec.state == 'submitted':
            if not employee._ff_is_manager_of(rec.employee_id, 'regularisation'):
                raise AccessError(self.env._('This request is outside your data access.'))
        elif rec.state == 'hr':
            if not self._ff_is_hr(employee.sudo().user_id) or rec.employee_id == employee:
                raise AccessError(self.env._('The manager approved this request; HR give the final approval.'))
        else:
            raise UserError(self.env._('Only requests waiting for an approval can be decided.'))
        first = rec.state == 'submitted'
        rec.message_post(body=self.env._('%(decision)s in the mobile app by %(name)s.',
                                         decision=self.env._('Approved') if approve else self.env._('Rejected'),
                                         name=employee.name))
        if approve and first:
            rec._ff_to_hr()
        else:
            rec._ff_finish(approve, employee.user_id.id or False)
        return rec

    def action_reset_draft(self):
        self.filtered(lambda r: r.state == 'rejected').write({'state': 'draft'})

    def _ff_apply_one(self):
        """One punch only: the punch-in opens the day (or moves its punch-in), the punch-out closes it."""
        self.ensure_one()
        Attendance = self.env['hr.attendance'].sudo()
        start, end = self.employee_id.sudo()._ff_day_bounds(self.date)
        day_rows = Attendance.search([('employee_id', '=', self.employee_id.id),
                                      ('check_in', '>=', start), ('check_in', '<', end)], order='check_in')
        if self.which == 'in':
            if day_rows:
                first = day_rows[0]
                if first.check_out and first.check_out <= self.check_in:
                    raise UserError(self.env._('The punch-in must be before the recorded punch-out.'))
                first.write({'check_in': self.check_in, 'ff_source': 'regularisation'})
                self.attendance_id = first
            else:
                self.attendance_id = Attendance.create({
                    'employee_id': self.employee_id.id, 'check_in': self.check_in, 'ff_source': 'regularisation'})
            return
        target = day_rows.filtered(lambda r: not r.check_out)[:1] or day_rows[-1:]
        if not target:
            raise UserError(self.env._(
                'There is no punch-in on %s yet. Approve the punch-in request for that day first.', self.date))
        if self.check_out <= target.check_in:
            raise UserError(self.env._('The punch-out must be after the punch-in (%s).', target.check_in))
        target.write({'check_out': self.check_out, 'ff_source': 'regularisation'})
        self.attendance_id = target

    def _ff_apply(self):
        self.ensure_one()
        if self.which in ('in', 'out'):
            return self._ff_apply_one()
        Attendance = self.env['hr.attendance'].sudo()
        overlapping = Attendance.search([
            ('employee_id', '=', self.employee_id.id),
            ('check_in', '<', self.check_out),
            '|', ('check_out', '=', False), ('check_out', '>', self.check_in),
        ])
        if len(overlapping) > 1:
            raise UserError(self.env._(
                'Several attendances overlap this period. Please correct them manually in Attendances.'))
        vals = {'check_in': self.check_in, 'check_out': self.check_out, 'ff_source': 'regularisation'}
        if overlapping:
            overlapping.write(vals)
            self.attendance_id = overlapping
        else:
            self.attendance_id = Attendance.create(dict(vals, employee_id=self.employee_id.id))
