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

    def _ff_check_approver(self):
        user = self.env.user
        if user.has_group('ff_base.group_ff_admin'):
            return
        approver = user.employee_id
        for rec in self:
            if not approver or not approver._ff_is_manager_of(rec.employee_id, 'regularisation'):
                raise AccessError(self.env._("Only the employee's manager can decide on this request."))

    def action_approve(self):
        self._ff_check_approver()
        for rec in self:
            if rec.state != 'submitted':
                raise UserError(self.env._('Only submitted requests can be approved.'))
            rec._ff_apply()
            rec.write({'state': 'approved', 'approver_id': self.env.uid, 'decided_at': fields.Datetime.now()})
            rec.sudo().activity_ids.unlink()

    def action_reject(self):
        self._ff_check_approver()
        for rec in self:
            if rec.state != 'submitted':
                raise UserError(self.env._('Only submitted requests can be rejected.'))
            rec.write({'state': 'rejected', 'approver_id': self.env.uid, 'decided_at': fields.Datetime.now()})
            rec.sudo().activity_ids.unlink()

    def _ff_decide_as(self, employee, approve):
        """Approve or reject from the mobile app on behalf of ``employee``."""
        self.ensure_one()
        rec = self.sudo()
        if not employee._ff_is_manager_of(rec.employee_id, 'regularisation'):
            raise AccessError(self.env._('This request is outside your data access.'))
        if rec.state != 'submitted':
            raise UserError(self.env._('Only submitted requests can be decided.'))
        if approve:
            rec._ff_apply()
        rec.write({
            'state': 'approved' if approve else 'rejected',
            'approver_id': employee.user_id.id or False,
            'decided_at': fields.Datetime.now(),
        })
        rec.message_post(body=self.env._('%(decision)s in the mobile app by %(name)s.',
                                         decision=self.env._('Approved') if approve else self.env._('Rejected'),
                                         name=employee.name))
        rec.activity_ids.unlink()
        if 'ff.notification' in self.env and rec.employee_id:
            title = self.env._('Regularisation Approved') if approve else self.env._('Regularisation Rejected')
            body = self.env._('Your attendance regularisation for %(date)s was %(status)s by %(manager)s.',
                              date=rec.date,
                              status=self.env._('approved') if approve else self.env._('rejected'),
                              manager=employee.name)
            self.env['ff.notification'].sudo().ff_push(
                title=title, body=body, kind='decision',
                employee=rec.employee_id, record=rec
            )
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
