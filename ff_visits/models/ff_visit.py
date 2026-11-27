from datetime import timedelta

from odoo import api, fields, models
from odoo.exceptions import UserError

from odoo.addons.ff_base.tools import get_settings, haversine_m, client_time

OUTCOMES = [
    ('met', 'Met client'),
    ('order', 'Order taken'),
    ('not_available', 'Client not available'),
    ('closed', 'Shop closed'),
    ('other', 'Other'),
]

# Why the visit was made. It decides what has to be done before checking out,
# so it is asked at check-out, when the person knows how the call actually went.
PURPOSES = [
    ('client_visit', 'Client Visit'),
    ('chiller_update', 'Weekly Chiller Update'),
    ('other', 'Other'),
]

MAX_PHOTOS = 5
AUTO_CLOSE_HOURS = 10


def _num(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def _strip_data_url(image):
    if isinstance(image, str) and image.startswith('data:') and ',' in image:
        return image.split(',', 1)[1]
    return image


class OffsiteConfirmation(Exception):
    """Check-in away from the client that the person has not yet confirmed as offsite."""

    def __init__(self, distance, radius, client):
        super().__init__(distance)
        self.distance, self.radius, self.client = distance, radius, client


class FfVisit(models.Model):
    _name = 'ff.visit'
    _description = 'Client Visit'
    _inherit = ['mail.thread']
    _order = 'check_in_at desc, id desc'

    employee_id = fields.Many2one('hr.employee', required=True, index=True, ondelete='cascade')
    team_id = fields.Many2one(related='employee_id.ff_team_id', store=True)
    partner_id = fields.Many2one('res.partner', string='Client', required=True, index=True, ondelete='restrict')
    state = fields.Selection([('ongoing', 'At Client'), ('done', 'Done')], default='ongoing', required=True, index=True)
    check_in_at = fields.Datetime(string='Check-in', required=True, default=fields.Datetime.now)
    check_out_at = fields.Datetime(string='Check-out')
    duration_min = fields.Integer(string='Duration (min)', compute='_compute_duration', store=True)
    check_in_lat = fields.Float(digits=(10, 7))
    check_in_lng = fields.Float(digits=(10, 7))
    check_in_accuracy = fields.Float(string='Accuracy (m)')
    check_in_mock = fields.Boolean(string='Mock Location')
    check_out_lat = fields.Float(digits=(10, 7))
    check_out_lng = fields.Float(digits=(10, 7))
    distance_m = fields.Integer(string='Distance from Client (m)')
    inside_geofence = fields.Boolean(string='At Client Location', default=True)
    location_captured = fields.Boolean(help='The client had no GPS location; it was saved from this check-in.')
    visit_type = fields.Selection([('onsite', 'Onsite'), ('offsite', 'Offsite')], default='onsite',
                                  required=True, index=True, tracking=True,
                                  help='Offsite: checked in away from the client, after confirming it in the app.')
    offsite_reason = fields.Char()
    ff_offline = fields.Boolean(string='Recorded Offline', readonly=True,
                                help='Checked in without network; synced later with the real times.')
    ff_unfinished = fields.Boolean(
        string='Task Not Finished', compute='_compute_ff_unfinished', store=True, index=True,
        help='Checked out without finishing the task (with a reason). The customer does not count as visited.')
    purpose = fields.Selection(PURPOSES, string='Visit Purpose', index=True, tracking=True,
                               help='What the call was for. A client visit is written up with notes '
                                    'and a photo; a chiller update is counted and then photographed.')
    outcome = fields.Selection(OUTCOMES, string='Outcome Code')
    outcome_id = fields.Many2one('ff.visit.outcome', string='Outcome', index=True)
    productive = fields.Boolean(related='outcome_id.productive', store=True)
    note = fields.Text()
    photo_count = fields.Integer(compute='_compute_photo_count')
    client_uuid = fields.Char(index=True, copy=False)
    auto_start = fields.Boolean(
        string='Started on Arrival', readonly=True,
        help='The app opened this visit when the person reached the customer.')
    auto_end = fields.Boolean(
        string='Closed on Leaving', readonly=True,
        help='The app closed this visit when the person left the customer.')

    _client_uuid_uniq = models.Constraint('UNIQUE(client_uuid)', 'This visit was already received.')

    @api.depends('check_in_at', 'check_out_at')
    def _compute_duration(self):
        for visit in self:
            visit.duration_min = int((visit.check_out_at - visit.check_in_at).total_seconds() // 60) \
                if visit.check_in_at and visit.check_out_at else 0

    def _compute_photo_count(self):
        counts = dict(self.env['ir.attachment'].sudo()._read_group(
            [('res_model', '=', self._name), ('res_id', 'in', self.ids)], ['res_id'], ['__count']))
        for visit in self:
            visit.photo_count = counts.get(visit.id, 0)

    @api.depends('partner_id', 'check_in_at')
    def _compute_display_name(self):
        for visit in self:
            visit.display_name = '%s - %s' % (visit.partner_id.name or '', visit.check_in_at or '')

    @api.model
    def ff_check_in(self, employee, partner, data):
        """Start a visit of ``employee`` at ``partner`` from the mobile app."""
        Visit = self.sudo()
        uuid = data.get('uuid') or False
        if uuid:
            existing = Visit.search([('client_uuid', '=', uuid)], limit=1)
            if existing:
                return existing
        ongoing = Visit.search([('employee_id', '=', employee.id), ('state', '=', 'ongoing')], limit=1)
        if ongoing:
            if ongoing.partner_id == partner:
                return ongoing
            raise UserError(self.env._('Check out from %s first.', ongoing.partner_id.display_name))

        lat, lng = _num(data.get('lat')), _num(data.get('lng'))
        if lat is None or lng is None:
            raise UserError(self.env._('Location is required to check in.'))
        settings = get_settings(self.env)
        is_mock = bool(data.get('mock'))
        if is_mock and not settings['allow_mock']:
            self.env['ff.compliance.log'].ff_log(employee, [{'type': 'mock_location', 'detail': 'Blocked visit check-in'}])
            raise UserError(self.env._('A fake GPS app was detected. Disable it to check in.'))

        partner = partner.sudo()
        try:
            at, offline = client_time(data)
        except ValueError as error:
            raise UserError(str(error))
        # Offline there was nobody to ask "offsite?": far away simply is offsite.
        offsite = bool(data.get('offsite')) or offline
        vals = {
            'employee_id': employee.id,
            'partner_id': partner.id,
            'check_in_at': at,
            'ff_offline': offline,
            'check_in_lat': lat,
            'check_in_lng': lng,
            'check_in_accuracy': _num(data.get('accuracy')) or 0.0,
            'check_in_mock': is_mock,
            'client_uuid': uuid,
            'auto_start': bool(data.get('auto')),
            # Asked when the visit starts: what has to be done during it depends
            # on the answer, so it is no use asking on the way out.
            'purpose': data.get('purpose') if data.get('purpose') in dict(PURPOSES) else False,
        }
        if partner._ff_has_location():
            distance = haversine_m(lat, lng, partner.partner_latitude, partner.partner_longitude)
            radius = partner._ff_radius()
            if data.get('task') and not offline:
                # A task is started at the customer, as far as its own setting says: the distance is set
                # for each task type, and a task that is switched off here keeps the old offsite question.
                task_radius = 200
                if 'ff.task.type' in self.env:
                    task_type = self.env['ff.task.type'].sudo().search([('code', '=', data.get('task'))], limit=1)
                    if task_type:
                        task_radius = (task_type.geofence_radius or 200) if task_type.geofence_required else None
                if task_radius:
                    radius = task_radius
                    if distance > radius:
                        raise UserError(self.env._(
                            'You are %(distance)s m away from %(client)s. This task can only be started within '
                            '%(radius)s m of the customer.', distance=int(distance), client=partner.name,
                            radius=radius))
            inside = distance <= radius
            if not inside and settings['visit_block_outside']:
                raise UserError(self.env._(
                    'You are %(distance)s m away from %(client)s. Move within %(radius)s m to check in.',
                    distance=int(distance), client=partner.name, radius=radius))
            if not inside and not offsite:
                # The app asks "offsite visit?" and sends the check-in again with offsite=True.
                raise OffsiteConfirmation(int(distance), radius, partner.name)
            vals.update(distance_m=int(distance), inside_geofence=inside,
                        visit_type='onsite' if inside else 'offsite',
                        offsite_reason=False if inside else (
                            data.get('offsite_reason') or (offline and self.env._('Checked in without network')) or False))
        else:
            # First visit of a client without coordinates: learn its location.
            partner.write({'partner_latitude': lat, 'partner_longitude': lng,
                           'date_localization': fields.Date.context_today(self)})
            vals.update(distance_m=0, inside_geofence=True, location_captured=True)

        visit = Visit.create(vals)
        partner.write({'ff_last_visit_at': visit.check_in_at, 'ff_last_visit_employee_id': employee.id})
        self.env['ff.location.ping'].ff_ingest(employee, [{
            'lat': lat, 'lng': lng, 'accuracy': vals['check_in_accuracy'], 'mock': is_mock, 'source': 'visit',
        }])
        return visit

    @api.model
    def ff_require_visit(self, employee, partner, at=None):
        """Orders, demands and payments are taken at the customer.

        Refused while checked in somewhere else. With no visit open, a visit at
        this customer earlier today is enough - an order queued offline may
        reach the server after the check-out.
        """
        Visit = self.sudo()
        ongoing = Visit.search([('employee_id', '=', employee.id), ('state', '=', 'ongoing')], limit=1)
        if ongoing:
            if ongoing.partner_id.commercial_partner_id != partner.commercial_partner_id:
                raise UserError(self.env._(
                    'You are checked in at %(here)s. Check out there before working on %(there)s.',
                    here=ongoing.partner_id.display_name, there=partner.display_name))
            return ongoing
        day = employee._ff_to_local(at).date() if at else employee._ff_today()
        start, end = employee._ff_day_bounds(day)
        today = Visit.search([('employee_id', '=', employee.id), ('check_in_at', '>=', start),
                              ('check_in_at', '<', end),
                              ('partner_id.commercial_partner_id', '=', partner.commercial_partner_id.id)],
                             order='check_in_at desc', limit=1)
        if not today:
            raise UserError(self.env._('Check in at %s first.', partner.display_name))
        return today

    @api.depends('note')
    def _compute_ff_unfinished(self):
        for visit in self:
            # The note the app writes when somebody checks out without finishing.
            visit.ff_unfinished = (visit.note or '').startswith('Left the task unfinished')

    def ff_check_out(self, data):
        self.ensure_one()
        visit = self.sudo()
        if visit.state == 'done':
            return visit
        lat, lng = _num(data.get('lat')), _num(data.get('lng'))
        note = (data.get('note') or '').strip() or False
        photos = [p for p in (data.get('photos') or []) if isinstance(p, str) and p][:MAX_PHOTOS]
        auto = bool(data.get('auto'))
        # Whatever it was opened for stands; a late answer is taken only when
        # nobody was asked at the start, as with a check-in the app made itself.
        purpose = visit.purpose or (
            data.get('purpose') if data.get('purpose') in dict(PURPOSES) else False)
        # A visit closed by a task has already been through that task's own steps,
        # which are stricter than the purpose rules and are enforced where they live.
        # A visit opened for something else - an order, a payment - has no purpose
        # to hold it to, and the task rules were enforced by the task itself.
        if not auto and not data.get('task') and purpose:
            # The purpose decides what a finished visit has to carry.
            if purpose == 'client_visit':
                if not note:
                    raise UserError(self.env._('Write the visit notes before checking out.'))
                if not photos and not visit.photo_count:
                    raise UserError(self.env._('Take the closing photo before checking out.'))
            elif purpose == 'chiller_update':
                counted = self.env['ff.stock.count'].sudo().search_count([
                    ('partner_id', '=', visit.partner_id.id),
                    ('employee_id', '=', visit.employee_id.id),
                    '|', ('visit_id', '=', visit.id), ('date', '>=', visit.check_in_at),
                ]) if 'ff.stock.count' in self.env else 1
                if not counted:
                    raise UserError(self.env._('Count the stock before checking out.'))
                if not photos and not visit.photo_count:
                    raise UserError(self.env._('Take the photo of the counted stock before checking out.'))

        outcome = self._ff_resolve_outcome(visit, data)
        if outcome.requires_note and not note:
            raise UserError(self.env._('Add a note for "%s".', outcome.name))
        if outcome.requires_photo and not photos and not visit.photo_count:
            raise UserError(self.env._('Add a photo for "%s".', outcome.name))
        code = outcome.code if outcome else data.get('outcome')
        try:
            at, offline = client_time(data)
        except ValueError as error:
            raise UserError(str(error))
        if auto and not note:
            note = self.env._('Closed by the app: left the customer.')
        visit.write({
            'auto_end': auto,
            'purpose': purpose or visit.purpose or ('other' if auto else False),
            'state': 'done',
            'check_out_at': max(at, visit.check_in_at),
            'ff_offline': visit.ff_offline or offline,
            'check_out_lat': lat or 0.0,
            'check_out_lng': lng or 0.0,
            'outcome_id': outcome.id or False,
            'outcome': code if code in dict(OUTCOMES) else 'other',
            'note': note,
        })
        if photos:
            self.env['ir.attachment'].sudo().create([{
                'name': 'visit_%s_%s.jpg' % (visit.id, index + 1),
                'datas': _strip_data_url(photo),
                'res_model': self._name,
                'res_id': visit.id,
                'mimetype': 'image/jpeg',
            } for index, photo in enumerate(photos)])
        if lat is not None and lng is not None:
            self.env['ff.location.ping'].ff_ingest(visit.employee_id, [{'lat': lat, 'lng': lng, 'source': 'visit'}])
        return visit

    def _ff_resolve_outcome(self, visit, data):
        """Outcome chosen in the app: by id, or by legacy code. Empty if none."""
        allowed = self.env['ff.visit.outcome'].ff_for(visit.employee_id, visit.partner_id)
        outcome_id = data.get('outcome_id')
        if outcome_id:
            outcome = allowed.filtered(lambda o: str(o.id) == str(outcome_id))
            if not outcome:
                raise UserError(self.env._('This outcome is not available for this visit.'))
            return outcome
        code = data.get('outcome')
        return allowed.filtered(lambda o: code and o.code == code)[:1]

    @api.model
    def _cron_auto_close(self):
        limit = fields.Datetime.now() - timedelta(hours=AUTO_CLOSE_HOURS)
        stale = self.sudo().search([('state', '=', 'ongoing'), ('check_in_at', '<', limit)])
        for visit in stale:
            visit.write({'state': 'done', 'check_out_at': visit.check_in_at + timedelta(hours=1),
                         'outcome': visit.outcome or 'other',
                         'note': (visit.note or '') + '\nAuto-closed: no check-out.'})
