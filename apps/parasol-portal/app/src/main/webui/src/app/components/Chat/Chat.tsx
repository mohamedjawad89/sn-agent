import config, { mlflowTraceUrl } from '@app/config';
import { faCommentDots, faPaperPlane } from '@fortawesome/free-regular-svg-icons';
import { faPlusCircle } from '@fortawesome/free-solid-svg-icons';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import { Button, Card, CardBody, CardHeader, Flex, FlexItem, Grid, GridItem, Panel, PanelMain, PanelMainBody, Stack, StackItem, Text, TextArea, TextContent, TextVariants, Tooltip } from '@patternfly/react-core';
import * as React from 'react';
import orb from '@app/assets/bgimages/orb.svg';
import { Initials } from '@app/components/Initials/Initials';
import axios from 'axios';
import { itsmApi } from '@app/config';

interface Frame {
    type: string;
    text: string;
    data: string;
}

interface Turn {
    query: string;
    frames: Frame[];
}

// Render a tool's JSON args string compactly, e.g. {"number":"INC0010004"} -> number=INC0010004
const prettyArgs = (data: string): string => {
    if (!data) return '';
    try {
        const obj = JSON.parse(data);
        return Object.entries(obj).map(([k, v]) => `${k}=${typeof v === 'string' ? v : JSON.stringify(v)}`).join(', ');
    } catch {
        return data;
    }
};

interface ChatProps {
    /** The record open on screen (INC… or CHG…), sent with each question as the turn's context. */
    recordNumber?: string;
    /** @deprecated use recordNumber; kept so the old claims screens still compile. */
    claimNumber?: string;
    onTurnComplete?: () => void;
}

const Chat: React.FunctionComponent<ChatProps> = ({ recordNumber, claimNumber, onTurnComplete }) => {
    const record = recordNumber ?? claimNumber ?? '';

    const [queryText, setQueryText] = React.useState('');
    const [turns, setTurns] = React.useState<Turn[]>([]);
    const [isBusy, setIsBusy] = React.useState(false);
    const [me, setMe] = React.useState<{ name?: string; username?: string }>({});
    React.useEffect(() => {
        axios.get(itsmApi('/me')).then(r => setMe(r.data || {})).catch(() => setMe({}));
    }, []);
    const wsUrl = config.backend_api_url.replace(/http/, 'ws').replace(/\/api$/, '/ws');
    const connection = React.useRef<WebSocket | null>(null);
    const chatBotAnswer = React.useRef<HTMLDivElement | null>(null);

    React.useEffect(() => {
        const ws = new WebSocket(wsUrl + '/query');

        ws.onopen = () => console.log('opened ws connection');
        ws.onclose = (e) => console.log('close ws connection: ', e.code, e.reason);

        ws.onmessage = (event) => {
            const data: Frame = JSON.parse(event.data);
            if (data.type === 'done') {
                setIsBusy(false);
                onTurnComplete && onTurnComplete();
                return;
            }
            // Append the frame to the current (last) turn.
            setTurns(prev => {
                if (prev.length === 0) return prev;
                const next = [...prev];
                const last = next[next.length - 1];
                next[next.length - 1] = { ...last, frames: [...last.frames, data] };
                return next;
            });
        };

        connection.current = ws;
        return () => {
            ws.close();
            console.log('WebSocket connection closed');
        };
    }, []);

    React.useEffect(() => {
        if (chatBotAnswer.current) {
            chatBotAnswer.current.scrollTop = chatBotAnswer.current.scrollHeight;
        }
    }, [turns]);

    const send = (query: string) => {
        if (connection.current?.readyState !== WebSocket.OPEN || !query) return;
        setTurns(prev => [...prev, { query, frames: [] }]);
        setIsBusy(true);
        // The wire field stays claimNumber (ClaimWebsocketChatBot reads it); it carries the record number.
        connection.current.send(JSON.stringify({ claimNumber: record, query }));
    };

    const sendQueryText = () => {
        send(queryText.trim());
        setQueryText('');
    };

    const resetMessageHistory = () => {
        setTurns([]);
        setIsBusy(false);
    };

    const renderFrame = (frame: Frame, key: number) => {
        switch (frame.type) {
            case 'tool':
                return (
                    <div key={key}>
                        <span className='tool-chip'>
                            called <span className='tool-chip-name'>{frame.text}</span>({prettyArgs(frame.data)})
                        </span>
                    </div>
                );
            case 'guardrail':
                return (
                    <div key={key} className='guardrail-banner'>
                        Guardrails: {frame.text}{frame.data ? ` (${frame.data})` : ''}
                    </div>
                );
            case 'mask':
                return (
                    <div key={key}>
                        <span className='mask-chip'>{frame.text}</span>
                    </div>
                );
            case 'error':
                return (
                    <div key={key}>
                        <span className='error-chip'>{frame.text}</span>
                    </div>
                );
            case 'answer':
                return (
                    <Text key={key} component={TextVariants.p} className='chat-answer-text'>{frame.text}</Text>
                );
            case 'trace':
                return (
                    <div key={key} className='trace-footer'>
                        <a href={mlflowTraceUrl(frame.text)} target='_blank' rel='noreferrer'
                            title='Open this turn in MLflow'>trace {frame.text}</a>
                    </div>
                );
            default:
                return null;
        }
    };

    return (
        <Card isRounded className='chat-card'>
            <CardHeader className='chat-card-header'>
                <TextContent>
                    <Text component={TextVariants.h3} className='chat-card-header-title'><FontAwesomeIcon icon={faCommentDots} />&nbsp;Brightline assistant</Text>
                </TextContent>
            </CardHeader>
            <CardBody className='chat-card-body'>
                <Stack>
                    <StackItem isFilled className='chat-bot-answer'>
                        <div ref={chatBotAnswer} style={{ height: '100%', overflowY: 'auto' }}>
                            <TextContent>
                                <Grid className='chat-item'>
                                    <GridItem span={1} className='grid-item-orb'><img src={orb} className='orb' /></GridItem>
                                    <GridItem span={11}>
                                        <Text component={TextVariants.p} className='chat-answer-text'>Hi! I am the Brightline service desk assistant. How can I help?</Text>
                                    </GridItem>
                                </Grid>
                                {turns.map((turn, ti) => (
                                    <React.Fragment key={ti}>
                                        <Grid className='chat-item'>
                                            <GridItem span={1} className='grid-item-orb'><Initials name={me.name} username={me.username} size={32} className='user-avatar' /></GridItem>
                                            <GridItem span={11}>
                                                <Text component={TextVariants.p} className='chat-question-text'>{turn.query}</Text>
                                            </GridItem>
                                        </Grid>
                                        <Grid className='chat-item'>
                                            <GridItem span={1} className='grid-item-orb'><img src={orb} className='orb' /></GridItem>
                                            <GridItem span={11}>
                                                {turn.frames.map((frame, fi) => renderFrame(frame, fi))}
                                            </GridItem>
                                        </Grid>
                                    </React.Fragment>
                                ))}
                            </TextContent>
                        </div>
                    </StackItem>
                    <StackItem className='chat-input-panel'>
                        <Panel variant="raised">
                            <PanelMain>
                                <PanelMainBody className='chat-input-panel-body'>
                                    <TextArea
                                        value={queryText}
                                        type="text"
                                        onChange={(_event, queryText) => setQueryText(queryText)}
                                        aria-label="query text input"
                                        placeholder='Ask me anything...'
                                        isDisabled={isBusy}
                                        onKeyPress={event => {
                                            if (event.key === 'Enter') {
                                                event.preventDefault();
                                                sendQueryText();
                                            }
                                        }}
                                    />
                                    <Flex>
                                        <FlexItem>
                                            <Tooltip content={<div>Start a new chat</div>}>
                                                <Button variant="link" onClick={resetMessageHistory} aria-label='StartNewChat'><FontAwesomeIcon icon={faPlusCircle} /></Button>
                                            </Tooltip>
                                        </FlexItem>
                                        <FlexItem align={{ default: 'alignRight' }}>
                                            <Tooltip content={<div>Send your query</div>}>
                                                <Button variant="link" onClick={sendQueryText} aria-label='SendQuery' isDisabled={isBusy}><FontAwesomeIcon icon={faPaperPlane} /></Button>
                                            </Tooltip>
                                        </FlexItem>
                                    </Flex>
                                </PanelMainBody>
                            </PanelMain>
                        </Panel>
                    </StackItem>
                    <StackItem>
                        <TextContent>
                            <Text className='chat-disclaimer'>Powered by AI. It may display inaccurate info, so please double-check the responses.</Text>
                        </TextContent>
                    </StackItem>
                </Stack>
            </CardBody>
        </Card >
    );
}

export { Chat };
