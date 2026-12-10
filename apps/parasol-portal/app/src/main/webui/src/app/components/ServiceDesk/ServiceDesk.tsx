import { itsmApi } from '@app/config';
import { Chat } from '@app/components/Chat/Chat';
import {
  Alert, Button, Card, CardBody, CardTitle, Flex, FlexItem, Grid, GridItem, Label, PageSection, Spinner, Text, TextContent,
  TextVariants,
} from '@patternfly/react-core';
import { Table, Tbody, Td, Th, Thead, Tr } from '@patternfly/react-table';
import axios from 'axios';
import * as React from 'react';
import { Link, useHistory } from 'react-router-dom';
import './ServiceDesk.css';

export interface ServiceHealth { name: string; status: string; since?: string; error_rate?: number; cause_change?: string; }
export interface Notice { notice_id: string; incident?: string; segment: string; template_id: string; recipients: number; sent_at?: string; sent_by?: string; extra_text?: string | null; }
export interface IncidentRow { number: string; short_description: string; priority: number; state: string; cmdb_ci?: string; opened_at?: string; }

/** "2026-12-17T13:25:00Z" -> "17 Dec, 13:25 UTC": one fixed format, so screenshots do not depend on the browser. */
export const when = (iso?: string): string => {
  if (!iso) return '—';
  const d = new Date(iso);
  if (isNaN(d.getTime())) return iso;
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getUTCDate()} ${months[d.getUTCMonth()]}, ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())} UTC`;
};

/** The error text the backend sent ({error}), else the HTTP failure. */
export const errorText = (e: unknown): string => {
  const ax = e as { response?: { data?: { error?: string } }; message?: string };
  return ax?.response?.data?.error || ax?.message || 'The request failed.';
};

const statusColor = (status: string): 'red' | 'gold' | 'green' | 'grey' =>
  status === 'down' ? 'red' : status === 'degraded' ? 'gold' : status === 'up' ? 'green' : 'grey';

const HealthStrip: React.FunctionComponent = () => {
  const [services, setServices] = React.useState<ServiceHealth[] | null>(null);
  const [error, setError] = React.useState<string | null>(null);
  React.useEffect(() => {
    axios.get(itsmApi('/health')).then(r => setServices(r.data.services)).catch(e => setError(errorText(e)));
  }, []);
  if (error) return <Alert variant="danger" isInline title="Service health could not be read">{error}</Alert>;
  if (!services) return <Spinner size="md" aria-label="Loading service health" />;
  return (
    <Flex spaceItems={{ default: 'spaceItemsSm' }} aria-label="Service health" role="list">
      {services.map(s => (
        <FlexItem key={s.name} role="listitem" data-testid={`health-${s.name}`}>
          <Card isCompact isFlat className={`health-card health-${s.status}`}>
            <CardBody>
              <Text component={TextVariants.small}>{s.name}</Text>
              <div><Label color={statusColor(s.status)}>{s.status}</Label></div>
              {s.status !== 'up' && (
                <Text component={TextVariants.small}>
                  since {when(s.since)}
                  {s.cause_change ? <> · after <Link to={`/changes?open=${s.cause_change}`}>{s.cause_change}</Link></> : null}
                </Text>
              )}
            </CardBody>
          </Card>
        </FlexItem>
      ))}
    </Flex>
  );
};

const OpenIncidents: React.FunctionComponent = () => {
  const history = useHistory();
  const [rows, setRows] = React.useState<IncidentRow[] | null>(null);
  const [total, setTotal] = React.useState(0);
  const [error, setError] = React.useState<string | null>(null);
  React.useEffect(() => {
    axios.get(itsmApi('/incidents'), { params: { state: 'open' } })
      .then(r => { setRows(r.data.incidents); setTotal(r.data.total); })
      .catch(e => setError(errorText(e)));
  }, []);
  if (error) return <Alert variant="danger" isInline title="Incidents could not be read">{error}</Alert>;
  if (!rows) return <Spinner size="md" aria-label="Loading incidents" />;
  return (
    <>
      <Table aria-label="Open incidents" variant="compact">
        <Thead>
          <Tr><Th>Number</Th><Th>Short description</Th><Th>Priority</Th><Th>State</Th><Th>Service</Th><Th>Opened</Th></Tr>
        </Thead>
        <Tbody>
          {rows.map(i => (
            <Tr key={i.number} isClickable onRowClick={() => history.push(`/incidents/${i.number}`)}>
              <Td dataLabel="Number" modifier="nowrap"><Link to={`/incidents/${i.number}`}>{i.number}</Link></Td>
              <Td dataLabel="Short description">{i.short_description}</Td>
              <Td dataLabel="Priority">P{i.priority}</Td>
              <Td dataLabel="State">{i.state.replace('_', ' ')}</Td>
              <Td dataLabel="Service">{i.cmdb_ci || '—'}</Td>
              <Td dataLabel="Opened">{when(i.opened_at)}</Td>
            </Tr>
          ))}
        </Tbody>
      </Table>
      {total > rows.length && <Text component={TextVariants.small}>Showing {rows.length} of {total} open incidents.</Text>}
    </>
  );
};

/** The Customer notices panel (WP20b): what package-ops recorded, newest first, with the incident and the sender. Nothing is really sent. */
const CustomerNotices: React.FunctionComponent<{ version: number }> = ({ version }) => {
  const [rows, setRows] = React.useState<Notice[] | null>(null);
  const [error, setError] = React.useState<string | null>(null);
  const [clicks, setClicks] = React.useState(0);
  // read again after every assistant turn (version) and on Refresh (clicks): a notice sent from the chat shows here
  React.useEffect(() => {
    let live = true;
    axios.get(itsmApi('/notices'))
      .then(r => { if (live) { setRows(r.data.notices); setError(null); } })
      .catch(e => { if (live) setError(errorText(e)); });
    return () => { live = false; };
  }, [version, clicks]);
  const refresh = <Button variant="link" isInline onClick={() => setClicks(c => c + 1)}>Refresh</Button>;
  if (error) return <Alert variant="warning" isInline title="Customer notices could not be read" actionLinks={refresh}>{error}</Alert>;
  if (!rows) return <Spinner size="md" aria-label="Loading customer notices" />;
  if (rows.length === 0) return <Text component={TextVariants.small}>No customer notices yet. {refresh}</Text>;
  return (
    <>
    <div className="notices-refresh">{refresh}</div>
    <Table aria-label="Customer notices" variant="compact">
      <Thead>
        <Tr><Th>Number</Th><Th>Incident</Th><Th>Segment</Th><Th>Template</Th><Th>Recipients</Th><Th>Sent by</Th><Th>Sent</Th></Tr>
      </Thead>
      <Tbody>
        {rows.map(n => (
          <Tr key={n.notice_id}>
            <Td dataLabel="Number" modifier="nowrap">{n.notice_id}</Td>
            <Td dataLabel="Incident" modifier="nowrap">
              {n.incident ? <Link to={`/incidents/${n.incident}`}>{n.incident}</Link> : '—'}
            </Td>
            <Td dataLabel="Segment">{n.segment}{n.extra_text ? <div className="notice-extra">{n.extra_text}</div> : null}</Td>
            <Td dataLabel="Template">{n.template_id}</Td>
            <Td dataLabel="Recipients">{n.recipients.toLocaleString('en-GB')}</Td>
            <Td dataLabel="Sent by">{n.sent_by || '—'}</Td>
            <Td dataLabel="Sent">{when(n.sent_at)}</Td>
          </Tr>
        ))}
      </Tbody>
    </Table>
    </>
  );
};

/** Service desk home: health strip, open incidents, customer notices, the assistant (no record open). */
const ServiceDesk: React.FunctionComponent = () => {
  const [turns, setTurns] = React.useState(0);
  return (
  <PageSection>
    <TextContent><Text component={TextVariants.h1}>Service desk</Text></TextContent>
    <Grid hasGutter className="simple-padding">
      <GridItem span={12}><HealthStrip /></GridItem>
      <GridItem span={12}>
        <Card isRounded>
          <CardTitle>Open incidents</CardTitle>
          <CardBody><OpenIncidents /></CardBody>
        </Card>
      </GridItem>
      <GridItem span={12}>
        <Card isRounded>
          <CardTitle>Customer notices</CardTitle>
          <CardBody><CustomerNotices version={turns} /></CardBody>
        </Card>
      </GridItem>
    </Grid>
    <Chat onTurnComplete={() => setTurns(t => t + 1)} />
  </PageSection>
  );
};

export { ServiceDesk };
