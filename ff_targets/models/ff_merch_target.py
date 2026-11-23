from odoo import api, fields, models


class FfMerchTarget(models.Model):
    """The bottles a merchandiser is to place at one outlet in a month."""
    _name = 'ff.merch.target'
    _description = 'Merchandiser Target per Outlet'
    _order = 'month desc, employee_id, partner_id'

    employee_id = fields.Many2one('hr.employee', string='Merchandiser', required=True, index=True, ondelete='cascade')
    partner_id = fields.Many2one('res.partner', string='Outlet', required=True, index=True, ondelete='cascade')
    month = fields.Date(required=True, index=True, help='Saved as the first day of the month.')
    bottles = fields.Integer(string='No. of Bottles')
    assigned_by_id = fields.Many2one('hr.employee', string='Assigned By', readonly=True)
    company_id = fields.Many2one(related='employee_id.company_id', store=True)

    _one_per_outlet_month = models.Constraint('UNIQUE(employee_id, partner_id, month)',
                                              'This outlet already has a target for that month.')

    @api.model_create_multi
    def create(self, vals_list):
        for vals in vals_list:
            if vals.get('month'):
                vals['month'] = fields.Date.to_date(vals['month']).replace(day=1)
        return super().create(vals_list)
