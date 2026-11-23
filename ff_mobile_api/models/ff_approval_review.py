from odoo import api, fields, models


class FfApprovalReview(models.Model):
    """A manager has looked at a document (a note, a purchase order, a payment) that only needs reviewing, not deciding."""
    _name = 'ff.approval.review'
    _description = 'Reviewed by a Manager'
    _order = 'id desc'

    res_model = fields.Char(required=True, index=True)
    res_id = fields.Integer(required=True, index=True)
    section = fields.Char(index=True, help='Which list it was reviewed in (debit, credit, po ...).')
    employee_id = fields.Many2one('hr.employee', required=True, index=True, ondelete='cascade')
    reviewed_at = fields.Datetime(default=fields.Datetime.now, readonly=True)

    _one_review = models.Constraint('UNIQUE(res_model, res_id, section, employee_id)',
                                    'This document was already reviewed by you.')

    @api.model
    def ff_reviewed_ids(self, employee, res_model, section=None):
        """The ids of ``res_model`` this manager has reviewed (in one list when ``section`` is given)."""
        domain = [('employee_id', '=', employee.id), ('res_model', '=', res_model)]
        if section:
            domain.append(('section', '=', section))
        return set(self.sudo().search(domain).mapped('res_id'))

    @api.model
    def ff_mark(self, employee, res_model, res_id, section=None):
        existing = self.sudo().search([('employee_id', '=', employee.id), ('res_model', '=', res_model),
                                       ('res_id', '=', res_id), ('section', '=', section or False)], limit=1)
        return existing or self.sudo().create({'employee_id': employee.id, 'res_model': res_model,
                                               'res_id': res_id, 'section': section or False})
