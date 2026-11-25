import base64

from odoo import fields, models
from odoo.exceptions import UserError


class FfClientVisitReportWizard(models.TransientModel):
    """Field Force > Reports > Client Visit Report: the same report as in the app, as a PDF or an Excel sheet."""
    _name = 'ff.client.visit.report.wizard'
    _description = 'Client Visit Report'

    date_from = fields.Date(required=True, default=fields.Date.context_today)
    date_to = fields.Date(required=True, default=fields.Date.context_today)
    employee_ids = fields.Many2many('hr.employee', string='Employees',
                                    help='Leave empty for everybody who works in the app.')

    def _ff_data(self, images):
        self.ensure_one()
        if self.date_to < self.date_from:
            raise UserError(self.env._('The end date is before the start date.'))
        employees = self.employee_ids or self.env['hr.employee'].sudo().search([('ff_app_access', '=', True)])
        viewer = self.env.user.employee_id or employees[:1]
        if not employees or not viewer:
            raise UserError(self.env._('There is nobody to report on.'))
        report = self.env['ff.app.report'].sudo().with_context(ff_report_images=images)
        data = report.ff_run('client_visit', viewer, employees, self.date_from, self.date_to)
        if data is None:
            raise UserError(self.env._('The Client Visit Report needs the Field Tasks module.'))
        return report, data

    def _ff_download(self, content, name, mimetype):
        attachment = self.env['ir.attachment'].create({
            'name': name, 'raw': content, 'mimetype': mimetype, 'res_model': self._name, 'res_id': self.id})
        return {'type': 'ir.actions.act_url', 'url': '/web/content/%s?download=true' % attachment.id, 'target': 'self'}

    def action_pdf(self):
        report, data = self._ff_data(images=True)
        who = ', '.join(self.employee_ids.mapped('name')) if self.employee_ids else self.env._('All employees')
        return self._ff_download(report.ff_pdf(data, who), 'Client_Visit_Report_%s_%s.pdf' % (self.date_from, self.date_to),
                                 'application/pdf')

    def action_xlsx(self):
        report, data = self._ff_data(images=False)
        who = ', '.join(self.employee_ids.mapped('name')) if self.employee_ids else self.env._('All employees')
        return self._ff_download(
            report.ff_xlsx(data, who), 'Client_Visit_Report_%s_%s.xlsx' % (self.date_from, self.date_to),
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
