#ifndef CIMMODES_EDITOR_EXTENSIONS_INCLUDED
#define CIMMODES_EDITOR_EXTENSIONS_INCLUDED

#include "cimgui.h"
#include "cimnodes_editor.h"

#ifdef CIMGUI_DEFINE_ENUMS_AND_STRUCTS
typedef enum {
    IconType_Flow = 0,
    IconType_Circle = 1,
    IconType_Square = 2,
    IconType_Grid = 3,
    IconType_RoundSquare = 4,
    IconType_Diamond = 5
} IconType;
#endif

#ifndef CIMGUI_DEFINE_ENUMS_AND_STRUCTS
#include "examples/blueprints-example/utilities/drawing.h"

typedef ax::Drawing::IconType IconType;
#endif

CIMGUI_API void ax_Widgets_Icon(const ImVec2_c size, IconType type, bool filled, const ImVec4_c color /* = ImVec4(1, 1, 1, 1) */, const ImVec4_c innerColor);

#endif
