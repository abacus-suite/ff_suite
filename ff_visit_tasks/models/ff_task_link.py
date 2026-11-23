"""A field task finished in the app closes the task a manager assigned for it."""
from odoo import api, fields, models


class FfTaskLogLink(models.Model):
    _inherit = 'ff.task.log'

    @api.model
    def ff_submit_from_app(self, employee, data):
        log = super().ff_submit_from_app(employee, data)
        if 'ff.task' in self.env:
            try:
                with self.env.cr.savepoint():
                    self._ff_close_assigned_task(log, employee, data)
            except Exception:  # noqa: BLE001 - recording the field task must never fail for this
                pass
        return log

    @api.model
    def _ff_close_assigned_task(self, log, employee, data):
        """Find the open task assigned to this person for this kind of work (and this customer) and mark it done."""
        Task = self.env['ff.task'].sudo()
        if 'category' not in Task._fields:
            return Task.browse()
        task = Task.browse()
        if data.get('assigned_task_id'):
            task = Task.browse(int(data['assigned_task_id'])).exists()
            if task.employee_id != employee:
                task = Task.browse()
        if not task:
            domain = [('employee_id', '=', employee.id), ('state', 'in', ('todo', 'in_progress')),
                      ('category', '=', log.task_type_id.code)]
            if log.partner_id:
                domain.append(('partner_id', 'in', (log.partner_id.id, False)))
            task = Task.search(domain, order='date_deadline, id', limit=1)
        if task and task.state != 'done':
            task.write({
                'state': 'done', 'done_at': fields.Datetime.now(), 'field_log_id': log.id,
                'visit_id': log.visit_id.id or False,
                'done_lat': log.latitude or 0.0, 'done_lng': log.longitude or 0.0,
                'done_note': task.done_note or self.env._('Done as the field task %s.', log.name),
            })
            task.message_post(body=self.env._('Finished through the field task %s.', log.name))
        return task
