import imgAvatar from '@app/assets/bgimages/avatar-user.svg';
import wordmark from '@app/assets/brightline-wordmark.svg';
import { itsmApi } from '@app/config';
import { IAppRoute, routes } from '@app/routes';
import {
  Avatar,
  Brand,
  Button,
  ButtonVariant,
  Masthead,
  MastheadBrand,
  MastheadContent,
  MastheadMain,
  MastheadToggle,
  Nav,
  NavItem,
  NavList,
  Page,
  PageSidebar,
  PageSidebarBody,
  SkipToContent,
  Text,
  TextContent,
  TextVariants,
  Toolbar,
  ToolbarContent,
  ToolbarItem
} from '@patternfly/react-core';
import { BarsIcon } from '@patternfly/react-icons';
import axios from 'axios';
import * as React from 'react';
import { NavLink, useLocation } from 'react-router-dom';

// SVGs outside assets/bgimages load as raw text (webpack.common.js); show the wordmark as a data URL.
const wordmarkSrc = 'data:image/svg+xml;utf8,' + encodeURIComponent(wordmark);

interface IAppLayout {
  children: React.ReactNode;
}

/** The signed-in person, from GET /api/itsm/me. */
export interface Me {
  username?: string;
  name?: string;
  role?: string;
}

const AppLayout: React.FunctionComponent<IAppLayout> = ({ children }) => {
  // Below PatternFly's xl breakpoint (1200px, e.g. inside a Showroom tab) an open sidebar overlays the page
  // and hides content, so start closed there; the masthead button still opens it.
  const [sidebarOpen, setSidebarOpen] = React.useState(window.innerWidth >= 1200);

  const [me, setMe] = React.useState<Me>({});
  React.useEffect(() => {
    axios.get(itsmApi('/me'))
      .then(response => setMe(response.data))
      .catch(error => console.error(error));
  }, []);
  const identity = me.name ? `${me.name}, ${me.role}` : (me.username || '');

  const headerToolbar = (
    <Toolbar id="toolbar" isFullHeight isStatic>
      <ToolbarContent>
        <ToolbarItem align={{ default: 'alignRight' }}>
          <TextContent>
            <Text component={TextVariants.p} className='masthead-identity' data-testid='masthead-identity'>
              {identity}
            </Text>
          </TextContent>
        </ToolbarItem>
        <ToolbarItem>
          <Avatar src={imgAvatar} alt="" border='light' className='avatar'/>
        </ToolbarItem>
        <ToolbarItem>
          <Button variant={ButtonVariant.link} component="a" href="/logout" className='masthead-logout'>Log out</Button>
        </ToolbarItem>
      </ToolbarContent>
    </Toolbar>
  );

  const Header = (
    <Masthead className='brightline-masthead'>
      <MastheadToggle>
        <Button variant="plain" onClick={() => setSidebarOpen(!sidebarOpen)} aria-label="Global navigation">
          <BarsIcon />
        </Button>
      </MastheadToggle>
      <MastheadMain>
        <MastheadBrand component="a" href="/">
          <Brand src={wordmarkSrc} alt="Brightline Service Desk" heights={{ default: '36px' }} />
        </MastheadBrand>
      </MastheadMain>
      <MastheadContent>
        {headerToolbar}
      </MastheadContent>
    </Masthead>
  );

  const location = useLocation();

  const renderNavItem = (route: IAppRoute, index: number) => (
    <NavItem key={`${route.label}-${index}`} id={`nav-${index}`} isActive={route.path === location.pathname}>
      <NavLink exact={route.exact} to={route.path}>
        {route.label}
      </NavLink>
    </NavItem>
  );

  const Sidebar = (
    <PageSidebar theme="dark">
      <PageSidebarBody isFilled>
        <Nav id="nav-desk" theme="dark" aria-label="Desk navigation">
          <NavList>
            {routes.map((route, idx) => !route.routes && route.label && renderNavItem(route, idx))}
          </NavList>
        </Nav>
      </PageSidebarBody>
    </PageSidebar>
  );

  const pageId = 'primary-app-container';

  const PageSkipToContent = (
    <SkipToContent onClick={(event) => {
      event.preventDefault();
      const primaryContentContainer = document.getElementById(pageId);
      primaryContentContainer && primaryContentContainer.focus();
    }} href={`#${pageId}`}>
      Skip to Content
    </SkipToContent>
  );
  return (
    <Page
      mainContainerId={pageId}
      header={Header}
      sidebar={sidebarOpen && Sidebar}
      onPageResize={(_event, { mobileView }) => { if (mobileView) { setSidebarOpen(false); } }}
      skipToContent={PageSkipToContent}>
      {children}
    </Page>
  );
};

export { AppLayout };
