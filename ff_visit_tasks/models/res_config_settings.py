from odoo import fields, models


class ResConfigSettings(models.TransientModel):
    _inherit = 'res.config.settings'

    ff_note_approval = fields.Selection([
        ('auto', 'The manager only reviews them'),
        ('manual', 'A manager approves each one'),
    ], string='Credit / Debit Notes', config_parameter='ff_base.note_review', default='auto',
        help='Debit notes for samples and free goods, and credit notes for damaged stock, are raised '
             'from the field. Choose whether a manager must approve each one or they stand as soon as they are raised.')
