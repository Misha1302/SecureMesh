"""Liveness is not launch authorization, even if an environment flag says true."""
import os
import delivery as d
from local_services import database

if __name__ == '__main__':
    d.BASE = 'https://127.0.0.1:' + os.getenv('SECUREMESH_TEST_HEALTH_PORT', '35239')
    os.environ['PRODUCTION_APPROVED'] = 'true'
    with database() as db, d.Server(db, legacy_bootstrap=False):
        assert d.request('/health/live') == {'status': 'live', 'productionApproved': False}
        assert d.request('/health/ready') == {'status': 'ready'}
    print('PASS liveness does not grant production approval; actual isolated HTTPS API')
