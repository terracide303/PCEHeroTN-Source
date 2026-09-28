#ifndef MENU_H
#define MENU_H
// Harness stub: hidparser.c includes menu.h for consumer-key events only.
#define MENU_EVENT_NONE   0
#define MENU_EVENT_UP     1
#define MENU_EVENT_DOWN   2
#define MENU_EVENT_LEFT   3
#define MENU_EVENT_RIGHT  4
#define MENU_EVENT_SELECT 5
#define MENU_EVENT_BACK   6
#define MENU_EVENT_SHOW   7
#define MENU_EVENT_HIDE   8
#define MENU_EVENT_TOGGLE 9
static inline void menu_notify(int e) { (void)e; }
#endif
